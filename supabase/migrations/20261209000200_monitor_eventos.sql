-- Monitor de Links 1.4: alertas da rede mandados pelo próprio roteador (pedido do Marco em 09/12/2026).
--
-- Motivo: no Multicenter Itaipu um roteador doméstico foi ligado pela porta LAN e passou a entregar IP na rede
-- administrativa (servidor DHCP desconhecido). O MikroTik detectou, mas só gravou no log; o aviso por WhatsApp
-- dos MikroTiks (CallMeBot) parou porque a cota gratuita acabou. Decisão do Marco: centralizar os avisos na
-- Plataforma (o WhatsApp volta depois, pelo Telegram, em cada roteador).
--
-- Como funciona:
--   * o roteador chama a rpc mon_evento (anon, mesmo token do script nervia-monitor) quando o alerta dispara;
--   * fica registrado em mon_eventos (o cliente que vê o local também vê os alertas);
--   * o aviso sai por e-mail para os mesmos destinatários das quedas (mon_avisos_destinos), na rodada seguinte
--     do cron "monitor-avisos" (até 2 min). O mesmo alerta (mesmo equipamento, tipo e detalhe) repetido em menos
--     de 6 h depois do anterior fica só registrado (o MikroTik repete o alerta de DHCP a cada hora enquanto o
--     aparelho continua na rede): um lembrete a cada ~6 h, não um e-mail por hora.
-- Nada muda para quem não usa: sem chamada do roteador, a tabela fica vazia.

create table if not exists public.mon_eventos (
  id               bigint generated always as identity primary key,
  equipamento_id   uuid not null references public.mon_equipamentos on delete cascade,
  tipo             text not null check (tipo in ('dhcp_clandestino', 'loop')),
  detalhe          text not null default '' check (length(detalhe) <= 300),
  em               timestamptz not null default now(),
  repetido         boolean not null default false,   -- o mesmo alerta já tinha vindo nas últimas 6 h: só registro, sem e-mail
  aviso_em         timestamptz,
  aviso_tentativas int not null default 0
);
create index if not exists mon_eventos_equip on public.mon_eventos (equipamento_id, em desc);

alter table public.mon_eventos enable row level security;
revoke all on public.mon_eventos from anon;
-- só entram pela mon_evento (o roteador); a tela só lê
revoke insert, update, delete on public.mon_eventos from authenticated;
drop policy if exists mon_eventos_ler on public.mon_eventos;
create policy mon_eventos_ler on public.mon_eventos for select using ((select public.mon_pode_ver_equip(equipamento_id)));

-- ---------------------------------------------------------------- recebimento (chamado pelo roteador)
create or replace function public.mon_evento(p_token text, p_dados jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  e public.mon_equipamentos; v_tipo text := coalesce(p_dados ->> 'tipo', ''); v_det text; v_rep boolean; v_id bigint;
begin
  if p_token is null or length(p_token) < 32 then raise exception 'token inválido'; end if;
  select * into e from public.mon_equipamentos where token_hash = encode(sha256(convert_to(p_token, 'UTF8')), 'hex') and ativo;
  if not found then raise exception 'token inválido ou equipamento inativo'; end if;
  if v_tipo not in ('dhcp_clandestino', 'loop') then raise exception 'tipo de alerta inválido'; end if;
  -- limite: no máximo 20 alertas por hora por equipamento
  if (select count(*) from public.mon_eventos where equipamento_id = e.id and em > now() - interval '1 hour') >= 20 then
    return jsonb_build_object('ok', false, 'motivo', 'limite');
  end if;
  -- detalhe: o que o roteador mandou (ex.: MAC do servidor DHCP), sem caracteres de controle e espaços repetidos
  v_det := left(btrim(regexp_replace(coalesce(p_dados ->> 'detalhe', ''), '[[:cntrl:][:space:]]+', ' ', 'g')), 300);
  -- serializa os alertas do mesmo equipamento (dois avisos ao mesmo tempo não viram dois e-mails)
  perform 1 from public.mon_equipamentos where id = e.id for update;
  v_rep := exists (select 1 from public.mon_eventos where equipamento_id = e.id and tipo = v_tipo and detalhe = v_det
                     and not repetido and em > now() - interval '6 hours');
  insert into public.mon_eventos (equipamento_id, tipo, detalhe, repetido) values (e.id, v_tipo, v_det, v_rep) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id, 'avisa', not v_rep);
end $$;
revoke execute on function public.mon_evento(text, jsonb) from public;
grant execute on function public.mon_evento(text, jsonb) to anon, authenticated;

-- ---------------------------------------------------------------- fila dos avisos de alerta da rede
create or replace function public._mon_eventos_fila()
returns table (evento_id bigint, tipo text, detalhe text, em timestamptz, local_id uuid, local text, cliente text, equipamento text, emails text[])
language sql stable security definer set search_path = public as $$
  select v.id, v.tipo, v.detalhe, v.em, lo.id, lo.nome, lo.cliente, e.nome,
    array(select distinct d.email from public.mon_avisos_destinos d where d.local_id is null or d.local_id = lo.id order by 1)
  from public.mon_eventos v
  join public.mon_equipamentos e on e.id = v.equipamento_id
  join public.mon_locais lo on lo.id = e.local_id
  where not v.repetido and v.aviso_em is null and v.aviso_tentativas < 3 and v.em > now() - interval '1 day'
    and e.ativo and lo.ativo
    and exists (select 1 from public.mon_avisos_destinos d where d.local_id is null or d.local_id = lo.id)
  order by v.em
  limit 50
$$;
revoke execute on function public._mon_eventos_fila() from public, anon, authenticated;

create or replace function public.mon_eventos_pendentes() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(f)), '[]'::jsonb) from public._mon_eventos_fila() f
$$;
revoke execute on function public.mon_eventos_pendentes() from public, anon, authenticated;

-- p_ok = algum destinatário recebeu: marca; senão soma uma tentativa (3 = desiste, fica em email_envios)
create or replace function public.mon_evento_marcar(p_ids bigint[], p_ok boolean) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if p_ok then
    update public.mon_eventos set aviso_em = now(), aviso_tentativas = 0 where id = any(p_ids);
  else
    update public.mon_eventos set aviso_tentativas = aviso_tentativas + 1 where id = any(p_ids);
  end if;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.mon_evento_marcar(bigint[], boolean) from public, anon, authenticated;

-- o cron "monitor-avisos" já chama a função só "where mon_avisos_tem()": agora também quando há alerta da rede
create or replace function public.mon_avisos_tem() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public._mon_avisos_fila()) or exists (select 1 from public._mon_eventos_fila())
$$;
revoke execute on function public.mon_avisos_tem() from public, anon, authenticated;

-- limpeza diária: alertas da rede ficam 1 ano (as medições continuam 15 dias)
create or replace function public.mon_limpar() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from public.mon_amostras where em < now() - interval '15 days';
  get diagnostics n = row_count;
  delete from public.mon_eventos where em < now() - interval '1 year';
  return n;
end $$;
revoke execute on function public.mon_limpar() from public, anon, authenticated;

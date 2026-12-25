-- Monitor de Links 1.5: estado do equipamento (pedido do Marco em 25/12/2026, com a tela de modelo): tráfego de
-- internet (recebimento e envio), portas Ethernet e nº de dispositivos conectados.
--
-- Como os dados chegam: um script COMPLEMENTAR no roteador ("nervia-estado", 1 vez por minuto) chama a rpc
-- mon_estado com o MESMO token do "nervia-monitor" (lido do próprio roteador): o script que já está instalado não
-- muda e o token não é trocado. O roteador manda os contadores de bytes da interface de cada link; a velocidade é
-- calculada aqui (diferença entre dois envios ÷ tempo = média do minuto).
-- Nada muda para quem não instalar: as tabelas ficam vazias e a situação dos links continua vindo da mon_registrar.
-- Dispositivos: só a QUANTIDADE (endereços entregues pelo DHCP do roteador). Nome, IP e MAC dos aparelhos não vêm.

-- último estado de cada equipamento
create table if not exists public.mon_estado_atual (
  equipamento_id uuid primary key references public.mon_equipamentos on delete cascade,
  em             timestamptz not null default now(),
  portas         jsonb not null default '[]'::jsonb,   -- [{n: nome, d: nome de fábrica, r: com cabo, x: desligada, v: velocidade}]
  trafego        jsonb not null default '[]'::jsonb,   -- [{k: link, i: interface, rx: bps, tx: bps}] (rx/tx nulos no 1º envio)
  dispositivos   int,                                  -- nulo = o roteador não é o servidor DHCP
  contadores     jsonb not null default '{}'::jsonb    -- {"link|interface": {rx, tx}} do último envio, para a próxima conta
);

-- tráfego minuto a minuto, por link, guardado por 15 dias (como as medições)
create table if not exists public.mon_trafego (
  equipamento_id uuid not null references public.mon_equipamentos on delete cascade,
  em             timestamptz not null default now(),
  chave          text not null,
  rx_bps         bigint not null,
  tx_bps         bigint not null,
  primary key (equipamento_id, em, chave)
);
create index if not exists mon_trafego_em on public.mon_trafego (em);

alter table public.mon_estado_atual enable row level security;
alter table public.mon_trafego enable row level security;
revoke all on public.mon_estado_atual, public.mon_trafego from anon, authenticated;
grant select (equipamento_id, em, portas, trafego, dispositivos) on public.mon_estado_atual to authenticated;
drop policy if exists mon_estado_ler on public.mon_estado_atual;
create policy mon_estado_ler on public.mon_estado_atual for select using ((select public.mon_pode_ver_equip(equipamento_id)));
-- mon_trafego não é lida direto: só pela mon_trafego_serie

-- ---------------------------------------------------------------- recebimento (chamado pelo roteador)
create or replace function public.mon_estado(p_token text, p_dados jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  e public.mon_equipamentos; a public.mon_estado_atual; it jsonb; v_portas jsonb := '[]'; v_traf jsonb := '[]'; v_cont jsonb := '{}';
  v_seg numeric; v_k text; v_i text; v_id text; v_rx numeric; v_tx numeric; v_arx numeric; v_atx numeric; v_brx bigint; v_btx bigint; v_disp int;
begin
  if p_token is null or length(p_token) < 32 then raise exception 'token inválido'; end if;
  select * into e from public.mon_equipamentos where token_hash = encode(sha256(convert_to(p_token, 'UTF8')), 'hex') and ativo;
  if not found then raise exception 'token inválido ou equipamento inativo'; end if;
  if jsonb_typeof(p_dados -> 'portas') is distinct from 'array' or jsonb_array_length(p_dados -> 'portas') > 64
     or jsonb_typeof(p_dados -> 'wan') is distinct from 'array' or jsonb_array_length(p_dados -> 'wan') > 8 then
    raise exception 'dados inválidos';
  end if;
  -- um envio por vez e no máximo 1 a cada 20 s por equipamento (contagem própria: não interfere na mon_registrar)
  perform pg_advisory_xact_lock(hashtextextended('mon_estado:' || e.id::text, 0));
  select * into a from public.mon_estado_atual where equipamento_id = e.id;
  if a.em > now() - interval '20 seconds' then return jsonb_build_object('ok', false, 'motivo', 'cedo'); end if;
  v_seg := extract(epoch from now() - a.em);

  for it in select * from jsonb_array_elements(p_dados -> 'portas') loop
    continue when coalesce(it ->> 'n', '') = '';
    v_portas := v_portas || jsonb_build_array(jsonb_build_object('n', left(it ->> 'n', 40), 'd', left(coalesce(it ->> 'd', ''), 20),
      'r', coalesce(it ->> 'r', '') = 'true', 'x', coalesce(it ->> 'x', '') = 'true', 'v', left(coalesce(it ->> 'v', ''), 20)));
  end loop;

  for it in select * from jsonb_array_elements(p_dados -> 'wan') loop
    v_k := coalesce(it ->> 'k', ''); v_i := left(coalesce(it ->> 'i', ''), 40); v_id := v_k || '|' || v_i;
    continue when v_k !~ '^[a-z0-9_-]{1,30}$' or v_cont ? v_id;
    -- o RouterOS pode separar os milhares com espaço
    v_rx := case when replace(it ->> 'rx', ' ', '') ~ '^\d{1,20}$' then replace(it ->> 'rx', ' ', '')::numeric end;
    v_tx := case when replace(it ->> 'tx', ' ', '') ~ '^\d{1,20}$' then replace(it ->> 'tx', ' ', '')::numeric end;
    continue when v_rx is null or v_tx is null;
    v_cont := v_cont || jsonb_build_object(v_id, jsonb_build_object('rx', v_rx, 'tx', v_tx));
    v_arx := (a.contadores -> v_id ->> 'rx')::numeric; v_atx := (a.contadores -> v_id ->> 'tx')::numeric;
    v_brx := null; v_btx := null;
    -- sem envio anterior, parado há mais de 10 min ou contador zerado (o roteador reiniciou): espera o próximo envio
    if v_arx is not null and v_seg <= 600 and v_rx >= v_arx and v_tx >= v_atx
       and greatest(v_rx - v_arx, v_tx - v_atx) * 8 / v_seg < 1e11 then
      v_brx := round((v_rx - v_arx) * 8 / v_seg); v_btx := round((v_tx - v_atx) * 8 / v_seg);
      insert into public.mon_trafego (equipamento_id, chave, rx_bps, tx_bps) values (e.id, v_k, v_brx, v_btx) on conflict do nothing;
    end if;
    v_traf := v_traf || jsonb_build_array(jsonb_build_object('k', v_k, 'i', v_i, 'rx', v_brx, 'tx', v_btx));
  end loop;

  -- sem servidor DHCP no roteador não dá para contar os aparelhos
  v_disp := case when coalesce(p_dados ->> 'dhcp', '') ~ '^[1-9]\d{0,3}$' and coalesce(p_dados ->> 'disp', '') ~ '^\d{1,6}$' then (p_dados ->> 'disp')::int end;
  insert into public.mon_estado_atual as x (equipamento_id, em, portas, trafego, dispositivos, contadores)
  values (e.id, now(), v_portas, v_traf, v_disp, v_cont)
  on conflict (equipamento_id) do update set em = excluded.em, portas = excluded.portas, trafego = excluded.trafego,
    dispositivos = excluded.dispositivos, contadores = excluded.contadores;
  return jsonb_build_object('ok', true, 'portas', jsonb_array_length(v_portas), 'links', jsonb_array_length(v_traf));
end $$;
revoke execute on function public.mon_estado(text, jsonb) from public;
grant execute on function public.mon_estado(text, jsonb) to anon, authenticated;

-- ---------------------------------------------------------------- série do gráfico (1, 6 ou 24 h)
-- soma dos links em cada envio, com a média por intervalo (1, 5 ou 15 min): no máximo ~97 pontos por consulta
create or replace function public.mon_trafego_serie(p_equip uuid, p_horas int default 1)
returns table (t timestamptz, rx bigint, tx bigint)
language sql stable security definer set search_path = public as $$
  with c as (select case when p_horas <= 1 then 1 when p_horas <= 6 then 6 else 24 end as h),
  p as (select h, case h when 1 then 60 when 6 then 300 else 900 end as passo from c),
  s as (select m.em, sum(m.rx_bps) as rx, sum(m.tx_bps) as tx from public.mon_trafego m, p
         where m.equipamento_id = p_equip and m.em > now() - make_interval(hours => p.h)
           and (select public.mon_pode_ver_equip(p_equip))
         group by m.em)
  select to_timestamp(floor(extract(epoch from s.em) / p.passo) * p.passo), round(avg(s.rx))::bigint, round(avg(s.tx))::bigint
    from s, p group by 1 order by 1
$$;
revoke execute on function public.mon_trafego_serie(uuid, int) from public, anon;
grant execute on function public.mon_trafego_serie(uuid, int) to authenticated;

-- limpeza diária: igual à da 1.4, mais o tráfego (15 dias)
create or replace function public.mon_limpar() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from public.mon_amostras where em < now() - interval '15 days';
  get diagnostics n = row_count;
  delete from public.mon_eventos where em < now() - interval '1 year';
  delete from public.mon_trafego where em < now() - interval '15 days';
  return n;
end $$;
revoke execute on function public.mon_limpar() from public, anon, authenticated;

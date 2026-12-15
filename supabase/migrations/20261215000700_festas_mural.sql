-- Mural de mensagens da festa (pedido do Marco em 15/12/2026: "criar um mural das mensagens para ela", 2º aniversário
-- da Marina). Página pública site/marina/mural.html, sem login, como a confirmação de presença (fes_confirmar).
--   * fes_mensagens: mensagem deixada no mural (nome, texto até 500). Aparece NA HORA (link só dos convidados);
--     a família esconde a que não quiser (oculta = true), nada se apaga.
--   * O "Recado para a Marina" da confirmação de presença também entra no mural (fes_respostas.recado_oculto
--     para esconder). Do convidado o mural mostra só nome e texto: nunca o WhatsApp.
--   * Mesmo limite da confirmação: 10 envios por hora por IP (fes_envios, contado junto).

create table if not exists public.fes_mensagens (
  id        bigint generated always as identity primary key,
  evento    text not null references public.fes_eventos (slug),
  nome      text not null check (length(nome) between 2 and 60),
  texto     text not null check (length(texto) between 2 and 500),
  oculta    boolean not null default false,
  ip        text,
  navegador text,
  criado_em timestamptz not null default now()
);
create index if not exists fes_mensagens_evento on public.fes_mensagens (evento, criado_em);
alter table public.fes_mensagens enable row level security;
revoke all on public.fes_mensagens from anon, authenticated;

alter table public.fes_respostas add column if not exists recado_oculto boolean not null default false;

-- Deixar uma mensagem (sem login).
create or replace function public.fes_mensagem_enviar(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_h jsonb := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
        v_ip text; v_nome text; v_texto text; v_id bigint;
begin
  if coalesce(p ->> 'site', '') <> '' then return jsonb_build_object('ok', true); end if;  -- campo escondido (robô)
  if not exists (select 1 from public.fes_eventos where slug = p ->> 'evento' and ativo) then
    raise exception 'Festa não encontrada.';
  end if;
  v_ip := coalesce(v_h ->> 'cf-connecting-ip', v_h ->> 'x-real-ip', nullif(trim(split_part(v_h ->> 'x-forwarded-for', ',', 1)), ''));
  if v_ip is not null and (select count(*) from public.fes_envios where ip = v_ip and em > now() - interval '1 hour') >= 10 then
    raise exception 'Muitas mensagens deste aparelho. Tente de novo mais tarde.';
  end if;
  v_nome := regexp_replace(trim(coalesce(p ->> 'nome', '')), '\s+', ' ', 'g');
  if length(v_nome) < 2 or length(v_nome) > 60 then raise exception 'Escreva o seu nome.'; end if;
  v_texto := regexp_replace(trim(coalesce(p ->> 'texto', '')), '\n{3,}', E'\n\n', 'g');
  if length(v_texto) < 2 then raise exception 'Escreva a mensagem.'; end if;
  if length(v_texto) > 500 then raise exception 'A mensagem pode ter até 500 letras.'; end if;
  if exists (select 1 from public.fes_mensagens where evento = p ->> 'evento' and lower(nome) = lower(v_nome)
             and texto = v_texto) then
    return jsonb_build_object('ok', true, 'repetida', true);  -- duplo clique / reenvio: não duplica
  end if;
  delete from public.fes_envios where em < now() - interval '2 days';
  insert into public.fes_envios (ip) values (v_ip);
  insert into public.fes_mensagens (evento, nome, texto, ip, navegador)
  values (p ->> 'evento', v_nome, v_texto, v_ip, left(v_h ->> 'user-agent', 300)) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;
revoke all on function public.fes_mensagem_enviar(jsonb) from public;
grant execute on function public.fes_mensagem_enviar(jsonb) to anon, authenticated;

-- O mural: mensagens + recados da confirmação, mais antigas primeiro. Escondidas só para a equipe Nervia (admin).
create or replace function public.fes_mural(p_evento text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_adm boolean := coalesce(public.eh_admin(), false);
begin
  return coalesce((select jsonb_agg(x order by x ->> 'quando') from (
      select jsonb_build_object('origem', 'mural', 'id', id, 'nome', nome, 'texto', texto, 'quando', criado_em,
                                'oculta', oculta) x
        from public.fes_mensagens where evento = p_evento and (not oculta or v_adm)
      union all
      select jsonb_build_object('origem', 'confirmacao', 'id', id, 'nome', nome, 'texto', recado, 'quando', criado_em,
                                'oculta', recado_oculto)
        from public.fes_respostas where evento = p_evento and recado <> '' and (not recado_oculto or v_adm)
    ) t), '[]'::jsonb);
end $$;
revoke all on function public.fes_mural(text) from public;
grant execute on function public.fes_mural(text) to anon, authenticated;

-- Esconder / mostrar de novo (só admin).
create or replace function public.fes_mural_ocultar(p_origem text, p_id bigint, p_oculta boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia esconde mensagens.'; end if;
  if p_origem = 'mural' then update public.fes_mensagens set oculta = p_oculta where id = p_id;
  elsif p_origem = 'confirmacao' then update public.fes_respostas set recado_oculto = p_oculta where id = p_id;
  else raise exception 'Origem inválida.'; end if;
  if not found then raise exception 'Mensagem não encontrada.'; end if;
end $$;
revoke all on function public.fes_mural_ocultar(text, bigint, boolean) from public, anon;
grant execute on function public.fes_mural_ocultar(text, bigint, boolean) to authenticated;

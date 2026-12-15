-- Quem gerencia a festa (pedido do Marco em 15/12/2026: "dar acesso ao pai e à mãe para gerenciar quem já registrou";
-- escolha dele: login próprio, sem ser administrador da Nervia).
--   * fes_gestores: login × festa. Quem está aqui vê as confirmações (com WhatsApp), o mural com as escondidas e
--     esconde/mostra mensagens, SÓ daquela festa. Não ganha app nem acesso a nada da Plataforma.
--   * Só a equipe Nervia (admin) inclui ou retira, pelo e-mail de um login que já existe (criado na Área do Cliente
--     → Administração → Logins, sem app). Auditoria festa_gestor_incluido / festa_gestor_retirado.

create table if not exists public.fes_gestores (
  evento    text not null references public.fes_eventos (slug),
  user_id   uuid not null references auth.users on delete cascade,
  criado_em timestamptz not null default now(),
  criado_por uuid,
  primary key (evento, user_id)
);
alter table public.fes_gestores enable row level security;
revoke all on public.fes_gestores from anon, authenticated;

create or replace function public.fes_pode_gerir(p_evento text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.eh_admin(), false)
      or exists (select 1 from public.fes_gestores where evento = p_evento and user_id = auth.uid())
$$;
revoke all on function public.fes_pode_gerir(text) from public, anon;
grant execute on function public.fes_pode_gerir(text) to authenticated;

-- Lista para a família: equipe Nervia ou quem gerencia a festa. A equipe Nervia recebe também quem gerencia.
create or replace function public.fes_respostas_ler(p_evento text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_adm boolean := coalesce(public.eh_admin(), false);
begin
  if not public.fes_pode_gerir(p_evento) then
    raise exception 'Este login não gerencia esta festa. Peça acesso à família (ou à Nervia).';
  end if;
  return jsonb_build_object(
    'evento', (select to_jsonb(e) from public.fes_eventos e where slug = p_evento),
    'admin', v_adm,
    'gestores', case when v_adm then coalesce((select jsonb_agg(jsonb_build_object('email', p.email, 'nome', p.nome,
        'desde', g.criado_em) order by g.criado_em) from public.fes_gestores g left join public.perfis p on p.user_id = g.user_id
        where g.evento = p_evento), '[]'::jsonb) end,
    'respostas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', nome, 'whatsapp', whatsapp, 'vai', vai,
        'adultos', adultos, 'criancas', criancas, 'recado', recado, 'envios', envios, 'criado_em', criado_em,
        'alterado_em', alterado_em) order by vai desc, lower(nome)) from public.fes_respostas where evento = p_evento), '[]'::jsonb));
end $$;
revoke all on function public.fes_respostas_ler(text) from public, anon;
grant execute on function public.fes_respostas_ler(text) to authenticated;

-- Mural: escondidas aparecem (marcadas) para quem gerencia a festa.
create or replace function public.fes_mural(p_evento text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_ger boolean := auth.uid() is not null and public.fes_pode_gerir(p_evento);
begin
  return coalesce((select jsonb_agg(x order by x ->> 'quando') from (
      select jsonb_build_object('origem', 'mural', 'id', id, 'nome', nome, 'texto', texto, 'quando', criado_em,
                                'oculta', oculta) x
        from public.fes_mensagens where evento = p_evento and (not oculta or v_ger)
      union all
      select jsonb_build_object('origem', 'confirmacao', 'id', id, 'nome', nome, 'texto', recado, 'quando', criado_em,
                                'oculta', recado_oculto)
        from public.fes_respostas where evento = p_evento and recado <> '' and (not recado_oculto or v_ger)
    ) t), '[]'::jsonb);
end $$;
revoke all on function public.fes_mural(text) from public;
grant execute on function public.fes_mural(text) to anon, authenticated;

create or replace function public.fes_mural_ocultar(p_origem text, p_id bigint, p_oculta boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_ev text;
begin
  if p_origem = 'mural' then select evento into v_ev from public.fes_mensagens where id = p_id;
  elsif p_origem = 'confirmacao' then select evento into v_ev from public.fes_respostas where id = p_id;
  else raise exception 'Origem inválida.'; end if;
  if v_ev is null then raise exception 'Mensagem não encontrada.'; end if;
  if not public.fes_pode_gerir(v_ev) then raise exception 'Somente quem gerencia a festa esconde mensagens.'; end if;
  if p_origem = 'mural' then update public.fes_mensagens set oculta = p_oculta where id = p_id;
  else update public.fes_respostas set recado_oculto = p_oculta where id = p_id; end if;
end $$;
revoke all on function public.fes_mural_ocultar(text, bigint, boolean) from public, anon;
grant execute on function public.fes_mural_ocultar(text, bigint, boolean) to authenticated;

-- Incluir / retirar quem gerencia (só a equipe Nervia), pelo e-mail de um login existente.
create or replace function public.fes_gestor_salvar(p_evento text, p_email text, p_incluir boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_user uuid; v_email text := lower(trim(coalesce(p_email, '')));
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia define quem gerencia a festa.'; end if;
  if not exists (select 1 from public.fes_eventos where slug = p_evento) then raise exception 'Festa não encontrada.'; end if;
  select user_id into v_user from public.perfis where lower(email) = v_email;
  if v_user is null then
    raise exception 'Não há login com o e-mail %. Crie antes em Área do Cliente → Administração → Logins (sem marcar app).', v_email;
  end if;
  if p_incluir then
    insert into public.fes_gestores (evento, user_id, criado_por) values (p_evento, v_user, auth.uid())
    on conflict do nothing;
    if found then perform public.auditar('festa_gestor_incluido', null, jsonb_build_object('festa', p_evento, 'email', v_email)); end if;
  else
    delete from public.fes_gestores where evento = p_evento and user_id = v_user;
    if found then perform public.auditar('festa_gestor_retirado', null, jsonb_build_object('festa', p_evento, 'email', v_email)); end if;
  end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.fes_gestor_salvar(text, text, boolean) from public, anon;
grant execute on function public.fes_gestor_salvar(text, text, boolean) to authenticated;

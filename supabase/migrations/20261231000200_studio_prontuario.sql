-- Nervia Studio 1.1: prontuário (pedido do Marco em 31/12/2026: "um local de prontuário que a Dra escreve o que precisa do paciente").
--
-- Sigilo: só lê e escreve quem está em std_pront_acesso, é membro do studio ativo e NÃO é da equipe Nervia. A equipe Nervia só
-- indica a PRIMEIRA pessoa responsável (é o que liga o prontuário do studio); dali em diante só a responsável autoriza ou retira.
-- Registro SOMENTE INCLUSÃO: correção é um complemento. Nada apaga prontuário (Lei 13.787/2018, art. 6º: guarda mínima de 20 anos),
-- por isso as chaves estrangeiras não têm cascade. As tabelas não são legíveis pela tela: só pelas funções, que registram na
-- auditoria quem abriu, imprimiu e escreveu, sem o conteúdo nem o nome do paciente.

create table public.std_pront_acesso (
  studio_id bigint not null references public.std_studios,
  user_id   uuid not null references auth.users on delete cascade,
  papel     text not null default 'profissional' check (papel in ('responsavel', 'profissional')),
  nome      text not null default '',        -- como sai no registro
  registro  text not null default '',        -- conselho e número (ex.: CREFITO-2 12345-F)
  criado_em timestamptz not null default now(),
  primary key (studio_id, user_id)
);
create unique index std_pront_um_responsavel on public.std_pront_acesso (studio_id) where papel = 'responsavel';

create table public.std_prontuario (
  id             bigint generated always as identity primary key,
  studio_id      bigint not null references public.std_studios,
  aluno_id       bigint not null,
  tipo           text not null check (tipo in ('avaliacao', 'evolucao', 'complemento')),
  complementa_id bigint references public.std_prontuario,
  atendido_em    timestamptz not null,       -- quando foi o atendimento
  campos         jsonb not null,
  autor_id       uuid not null,              -- sem FK: o registro fica mesmo que o login seja excluído
  autor_nome     text not null,
  autor_registro text not null,
  chave          uuid not null unique,       -- do navegador: reenvio depois de falha de rede não duplica
  criado_em      timestamptz not null default now(),
  check ((tipo = 'complemento') = (complementa_id is not null)),
  foreign key (aluno_id, studio_id) references public.std_alunos (id, studio_id)
);
create index std_prontuario_aluno on public.std_prontuario (aluno_id, atendido_em);

alter table public.std_pront_acesso enable row level security;
alter table public.std_prontuario enable row level security;
revoke all on public.std_pront_acesso, public.std_prontuario from anon, authenticated;

create or replace function public._std_pront_imutavel() returns trigger language plpgsql as $$
begin raise exception 'O prontuário não pode ser alterado nem apagado. Registre um complemento.'; end $$;
create trigger std_prontuario_imutavel before update or delete on public.std_prontuario for each row execute function public._std_pront_imutavel();
create trigger std_prontuario_truncar before truncate on public.std_prontuario for each statement execute function public._std_pront_imutavel();

create or replace function public._std_pront_pode(p_studio bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select not public.eh_admin() and public.std_pode(p_studio)
    and exists (select 1 from public.std_pront_acesso where studio_id = p_studio and user_id = auth.uid())
$$;
create or replace function public._std_pront_exigir(p_studio bigint) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if p_studio is null or not coalesce(public._std_pront_pode(p_studio), false) then
    raise exception 'Seu login não tem acesso ao prontuário. Quem autoriza é a pessoa responsável do studio.'; end if;
end $$;

-- O que a tela precisa saber: se o login lê o prontuário, os dados profissionais dele e, para a responsável, quem mais lê.
create or replace function public.std_pront_situacao(p_studio bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare a public.std_pront_acesso; v_pode boolean; v_r jsonb;
begin
  perform public._std_exigir(p_studio);
  v_pode := public._std_pront_pode(p_studio);
  v_r := jsonb_build_object('pode', v_pode, 'ligado', exists (select 1 from public.std_pront_acesso where studio_id = p_studio and papel = 'responsavel'));
  if v_pode then
    select * into a from public.std_pront_acesso where studio_id = p_studio and user_id = auth.uid();
    v_r := v_r || jsonb_build_object('responsavel', a.papel = 'responsavel', 'nome', a.nome, 'registro', a.registro);
  end if;
  if a.papel = 'responsavel' then
    v_r := v_r || jsonb_build_object('equipe', coalesce((select jsonb_agg(jsonb_build_object('email', p.email, 'nome', p.nome, 'pode', x.user_id is not null) order by p.email)
      from public.std_membros m join public.perfis p using (user_id) left join public.std_pront_acesso x on x.studio_id = m.studio_id and x.user_id = m.user_id
      where m.studio_id = p_studio and m.user_id <> auth.uid() and not p.admin), '[]'));
  elsif public.eh_admin() then
    v_r := v_r || jsonb_build_object('quem', (select p.email from public.std_pront_acesso x join public.perfis p using (user_id) where x.studio_id = p_studio and x.papel = 'responsavel'));
  end if;
  return v_r;
end $$;

create or replace function public.std_pront_acesso_salvar(p_studio bigint, p_email text, p_incluir boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_u uuid; v_papel text := 'profissional'; v_adm boolean := public.eh_admin();
begin
  perform public._std_exigir(p_studio);
  perform pg_advisory_xact_lock(hashtext('std_pront'), p_studio::int);
  if v_adm then
    if not coalesce(p_incluir, false) then raise exception 'Só a pessoa responsável retira acesso ao prontuário.'; end if;
    if exists (select 1 from public.std_pront_acesso where studio_id = p_studio and papel = 'responsavel') then
      raise exception 'O prontuário já tem responsável. Só ela autoriza outras pessoas.'; end if;
    v_papel := 'responsavel';
  elsif not public._std_pront_pode(p_studio) or not exists (select 1 from public.std_pront_acesso where studio_id = p_studio and user_id = auth.uid() and papel = 'responsavel') then
    raise exception 'Só a pessoa responsável define quem lê o prontuário.';
  end if;
  select p.user_id into v_u from public.perfis p join public.std_membros m on m.user_id = p.user_id and m.studio_id = p_studio
    where lower(p.email) = lower(btrim(p_email)) and not p.admin;
  if v_u is null then raise exception 'Este login não usa este studio (ou é da equipe Nervia, que não pode ver prontuário).'; end if;
  if v_u = auth.uid() then raise exception 'Você já é a pessoa responsável.'; end if;
  if p_incluir then
    insert into public.std_pront_acesso (studio_id, user_id, papel) values (p_studio, v_u, v_papel)
      on conflict (studio_id, user_id) do update set papel = excluded.papel;
  else
    delete from public.std_pront_acesso where studio_id = p_studio and user_id = v_u;
  end if;
  perform public._std_auditar(case when p_incluir then 'prontuario_acesso_liberado' else 'prontuario_acesso_retirado' end, p_studio,
    jsonb_build_object('login', p_email, 'papel', v_papel));
end $$;

create or replace function public.std_pront_meus_dados(p_studio bigint, p_nome text, p_registro text) returns void
language plpgsql security definer set search_path = public as $$
declare v_n text := btrim(coalesce(p_nome, '')); v_r text := btrim(coalesce(p_registro, '')); a public.std_pront_acesso;
begin
  perform public._std_pront_exigir(p_studio);
  if length(v_n) not between 5 and 80 then raise exception 'Informe o seu nome completo.'; end if;
  if length(v_r) not between 4 and 40 or v_r !~ '[0-9]' then raise exception 'Informe o conselho e o número do registro (ex.: CREFITO-2 12345-F).'; end if;
  select * into a from public.std_pront_acesso where studio_id = p_studio and user_id = auth.uid();
  update public.std_pront_acesso set nome = v_n, registro = v_r where studio_id = p_studio and user_id = auth.uid();
  perform public._std_auditar('prontuario_dados_profissionais', p_studio, jsonb_build_object('antes', jsonb_build_object('nome', a.nome, 'registro', a.registro),
    'depois', jsonb_build_object('nome', v_n, 'registro', v_r)));
end $$;

create or replace function public.std_pront_ler(p_aluno bigint, p_imprimir boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_st bigint;
begin
  select studio_id into v_st from public.std_alunos where id = p_aluno;
  perform public._std_pront_exigir(v_st);
  perform public._std_auditar(case when p_imprimir then 'prontuario_impresso' else 'prontuario_aberto' end, v_st, jsonb_build_object('aluno', p_aluno));
  return coalesce((select jsonb_agg(to_jsonb(r) - 'studio_id' - 'autor_id' - 'chave' order by r.atendido_em, r.id) from public.std_prontuario r where r.aluno_id = p_aluno), '[]');
end $$;

-- p: aluno_id, tipo, complementa_id, dia, hora, campos {…}, chave
create or replace function public.std_pront_registrar(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_al bigint := (p ->> 'aluno_id')::bigint; v_st bigint; v_tipo text := p ->> 'tipo'; v_c jsonb := '{}'; v_k text; v_v text; v_em timestamptz;
        v_id bigint; v_chave uuid := (p ->> 'chave')::uuid; a public.std_pront_acesso; o public.std_prontuario; v_chaves text[];
begin
  select studio_id into v_st from public.std_alunos where id = v_al;
  perform public._std_pront_exigir(v_st);
  select * into a from public.std_pront_acesso where studio_id = v_st and user_id = auth.uid();
  if a.nome = '' or a.registro = '' then raise exception 'Antes de escrever, preencha o seu nome e registro profissional em Configuração → Prontuário.'; end if;
  if v_chave is null then raise exception 'Registro sem identificação. Atualize a página.'; end if;
  select id into v_id from public.std_prontuario where chave = v_chave and aluno_id = v_al and autor_id = auth.uid();
  if v_id is not null then return v_id; end if;
  v_chaves := case v_tipo when 'avaliacao' then array['nome_completo','nascimento','genero','estado_civil','naturalidade','profissao','endereco','queixa','historico','exame','exames_complementares','diagnostico','objetivos','plano']
    when 'evolucao' then array['texto'] when 'complemento' then array['texto'] end;
  if v_chaves is null then raise exception 'Tipo de registro inválido.'; end if;
  foreach v_k in array v_chaves loop
    v_v := btrim(coalesce(p -> 'campos' ->> v_k, ''), E' \t\r\n');
    if length(v_v) > 10000 then raise exception 'Texto longo demais: cada campo aceita até 10.000 letras.'; end if;
    if v_v <> '' then v_c := v_c || jsonb_build_object(v_k, v_v); end if;
  end loop;
  if v_tipo = 'avaliacao' and not v_c ? 'queixa' then raise exception 'Escreva a queixa principal.'; end if;
  if v_tipo <> 'avaliacao' and not v_c ? 'texto' then raise exception 'Escreva o registro.'; end if;
  if v_tipo = 'complemento' then
    select * into o from public.std_prontuario where id = (p ->> 'complementa_id')::bigint and aluno_id = v_al and tipo <> 'complemento';
    if not found then raise exception 'Registro a complementar não encontrado.'; end if;
    v_em := now();
  else
    v_em := ((p ->> 'dia')::date + (p ->> 'hora')::time) at time zone 'America/Sao_Paulo';
    if v_em is null then raise exception 'Informe o dia e a hora do atendimento.'; end if;
    if v_em > now() + interval '5 minutes' then raise exception 'O atendimento não pode estar no futuro.'; end if;
  end if;
  insert into public.std_prontuario (studio_id, aluno_id, tipo, complementa_id, atendido_em, campos, autor_id, autor_nome, autor_registro, chave)
  values (v_st, v_al, v_tipo, o.id, v_em, v_c, auth.uid(), a.nome, a.registro, v_chave) returning id into v_id;
  perform public._std_auditar('prontuario_registrado', v_st, jsonb_build_object('aluno', v_al, 'registro', v_id, 'tipo', v_tipo));
  return v_id;
end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as r, p.proname as n from pg_proc p where p.pronamespace = 'public'::regnamespace and (p.proname like 'std\_pront%' or p.proname like '\_std\_pront%') loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.r);
    if f.n like 'std\_%' then execute format('grant execute on function %s to authenticated', f.r); end if;
  end loop;
end $$;

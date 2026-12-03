-- TurboLiga: card administrador e senha dos grupos à vista (pedido do Marco em 03/12/2026:
-- "como admin devo poder ver as senhas ou criar novas; criei a senha do grupo Patriotas e não sei qual foi").
--
-- * Senha de GRUPO = código de convite que se passa à turma: passa a ficar guardada também em texto
--   (cor_grupos.senha_texto) e aparece só para quem criou o grupo e para o card administrador.
--   Grupos antigos só têm o hash: a senha não pode ser recuperada, só trocada (cor_grupo_senha).
-- * Senha de CARD continua só em hash (ninguém vê, nem o admin): o admin define uma nova
--   (cor_admin_card_senha), o card sai dos aparelhos e o dono troca depois em "trocar a senha".
-- * cor_jogadores.admin: marcado só por SQL (aqui, o card MarcoViana). Ações do admin vão para a auditoria
--   (sem a senha).

alter table public.cor_jogadores add column if not exists admin boolean not null default false;
alter table public.cor_grupos add column if not exists senha_texto text;

update public.cor_jogadores set admin = true where lower(apelido) = 'marcoviana';

create or replace function public._cor_eu(j public.cor_jogadores) returns jsonb language sql stable as $$
  select jsonb_build_object('id', j.id, 'apelido', j.apelido, 'carta', public._cor_carta(j.piloto, j.nivel),
                            'nivel', j.nivel, 'xp', j.xp, 'corridas', j.corridas, 'tem_senha', j.senha_hash is not null,
                            'admin', j.admin)
$$;

create or replace function public._cor_admin(p_token text) returns public.cor_jogadores
language plpgsql stable security definer set search_path = public as $$
declare j public.cor_jogadores := public._cor_jogador(p_token);
begin
  if not j.admin then raise exception 'Somente o card administrador pode fazer isso.'; end if;
  return j;
end $$;

create or replace function public._cor_auditar(j public.cor_jogadores, p_acao text, p_det jsonb) returns void
language sql security definer set search_path = public as $$
  insert into public.auditoria (user_id, email, nome, papel, acao, cnpj, detalhes, ip, navegador)
  values (null, null, 'TurboLiga: card ' || j.apelido, 'sistema', p_acao, null,
          p_det || jsonb_build_object('admin_id', j.id), public._cor_ip(),
          left(coalesce(nullif(current_setting('request.headers', true), '')::jsonb ->> 'user-agent', ''), 300))
$$;

-- criar grupo: igual ao anterior, guardando também a senha em texto
create or replace function public.cor_grupo_criar(p_token text, p_nome text, p_senha text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  j public.cor_jogadores := public._cor_jogador(p_token);
  v_nome text := regexp_replace(trim(coalesce(p_nome, '')), '\s+', ' ', 'g');
  v_cod text; v_sal text := replace(gen_random_uuid()::text, '-', ''); v_id uuid;
begin
  if length(v_nome) < 3 or length(v_nome) > 30 then raise exception 'O nome do grupo precisa ter de 3 a 30 caracteres.'; end if;
  if length(coalesce(p_senha, '')) < 4 or length(p_senha) > 40 then raise exception 'A senha precisa ter de 4 a 40 caracteres.'; end if;
  if exists (select 1 from public.cor_grupos where lower(nome) = lower(v_nome)) then raise exception 'Já existe um grupo com esse nome.'; end if;
  if (select count(*) from public.cor_grupos where criado_por = j.id) >= 20 then raise exception 'Você já criou 20 grupos, o máximo.'; end if;
  loop
    v_cod := 'TL-' || (select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + floor(random() * 32)::int, 1), '')
                         from generate_series(1, 4));
    exit when not exists (select 1 from public.cor_grupos where codigo = v_cod);
  end loop;
  insert into public.cor_grupos (codigo, nome, sal, senha_hash, senha_texto, criado_por)
  values (v_cod, v_nome, v_sal, public._cor_hash(v_sal || p_senha), p_senha, j.id) returning id into v_id;
  insert into public.cor_membros (grupo_id, jogador_id) values (v_id, j.id);
  return jsonb_build_object('codigo', v_cod, 'nome', v_nome);
end $$;

-- trocar a senha do grupo: quem criou ou o admin
create or replace function public.cor_grupo_senha(p_token text, p_codigo text, p_nova text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  j public.cor_jogadores := public._cor_jogador(p_token);
  g public.cor_grupos; v_sal text := replace(gen_random_uuid()::text, '-', '');
begin
  select * into g from public.cor_grupos where codigo = upper(trim(coalesce(p_codigo, '')));
  if not found then raise exception 'Não existe grupo com esse código.'; end if;
  if g.criado_por is distinct from j.id and not j.admin then raise exception 'Só quem criou o grupo pode trocar a senha.'; end if;
  if length(coalesce(p_nova, '')) < 4 or length(p_nova) > 40 then raise exception 'A senha precisa ter de 4 a 40 caracteres.'; end if;
  update public.cor_grupos set sal = v_sal, senha_hash = public._cor_hash(v_sal || p_nova), senha_texto = p_nova where id = g.id;
  if g.criado_por is distinct from j.id then
    perform public._cor_auditar(j, 'corrida_grupo_senha_admin', jsonb_build_object('grupo', g.nome, 'codigo', g.codigo));
  end if;
  return jsonb_build_object('codigo', g.codigo, 'nome', g.nome, 'senha', p_nova);
end $$;

-- meus grupos: a senha aparece para quem criou e para o admin (vazia = grupo antigo, senha desconhecida)
create or replace function public.cor_meus_grupos(p_token text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare j public.cor_jogadores := public._cor_jogador(p_token);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('codigo', g.codigo, 'nome', g.nome, 'criei', g.criado_por = j.id,
                                                       'pode_senha', g.criado_por = j.id or j.admin,
                                                       'senha', case when g.criado_por = j.id or j.admin then g.senha_texto end,
                                                       'membros', (select count(*) from public.cor_membros x where x.grupo_id = g.id))
                                    order by g.nome)
                     from public.cor_membros m join public.cor_grupos g on g.id = m.grupo_id where m.jogador_id = j.id), '[]'::jsonb);
end $$;

-- admin: todos os grupos e todos os cards
create or replace function public.cor_admin_lista(p_token text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare j public.cor_jogadores := public._cor_admin(p_token);
begin
  return jsonb_build_object(
    'grupos', coalesce((select jsonb_agg(jsonb_build_object('codigo', g.codigo, 'nome', g.nome, 'senha', g.senha_texto,
                          'criador', (select apelido from public.cor_jogadores c where c.id = g.criado_por),
                          'membros', (select count(*) from public.cor_membros x where x.grupo_id = g.id),
                          'criado_em', g.criado_em) order by lower(g.nome)) from public.cor_grupos g), '[]'::jsonb),
    'cards', coalesce((select jsonb_agg(jsonb_build_object('apelido', c.apelido, 'nivel', c.nivel, 'corridas', c.corridas,
                          'tem_senha', c.senha_hash is not null, 'admin', c.admin, 'criado_em', c.criado_em,
                          'aparelhos', (select count(*) from public.cor_sessoes s where s.jogador_id = c.id))
                          order by lower(c.apelido)) from public.cor_jogadores c), '[]'::jsonb));
end $$;

-- admin: nova senha de um card (o card sai de todos os aparelhos, menos do próprio admin quando é o card dele)
create or replace function public.cor_admin_card_senha(p_token text, p_apelido text, p_nova text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  j public.cor_jogadores := public._cor_admin(p_token);
  c public.cor_jogadores; v_sal text := replace(gen_random_uuid()::text, '-', '');
begin
  select * into c from public.cor_jogadores where lower(apelido) = lower(trim(coalesce(p_apelido, '')));
  if not found then raise exception 'Não existe card com esse apelido.'; end if;
  perform public._cor_senha_valida(p_nova);
  update public.cor_jogadores set senha_sal = v_sal, senha_hash = public._cor_senha(v_sal, p_nova) where id = c.id;
  delete from public.cor_sessoes where jogador_id = c.id and token_hash <> public._cor_hash(p_token);
  delete from public.cor_tentativas where jogador_id = c.id and tipo = 'login';
  perform public._cor_auditar(j, 'corrida_card_senha_admin', jsonb_build_object('card', c.apelido, 'card_id', c.id));
  return jsonb_build_object('apelido', c.apelido);
end $$;

revoke execute on function public._cor_admin(text), public._cor_auditar(public.cor_jogadores, text, jsonb) from public, anon, authenticated;
revoke execute on function public.cor_grupo_senha(text, text, text), public.cor_admin_lista(text),
  public.cor_admin_card_senha(text, text, text) from public;
grant execute on function public.cor_grupo_senha(text, text, text), public.cor_admin_lista(text),
  public.cor_admin_card_senha(text, text, text) to anon, authenticated;

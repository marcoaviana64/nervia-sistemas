-- NVFidelidade 1.0 (app "fidelidade", prefixo fid_; pedido do Marco em 02/01/2027): cartão fidelidade de qualquer empresa
-- cliente da Nervia. A pessoa lê o QR code da loja, faz o cadastro e ganha os pontos de boas-vindas; a cada compra lançada
-- pela equipe ganha pontos por real; conforme a pontuação, tem desconto. NÃO lê nem grava nada dos outros apps (lin_*, etc.).
--
-- Nenhuma tabela é lida direto pela tela (RLS sem policy + revoke): tudo passa pelas funções fid_*.
--   anon  = fid_publico, fid_cadastrar, fid_cartao, fid_novidades (o "codigo" do cartão é o segredo do link)
--   login = papel em fid_membros (gestor | atendente) ou equipe Nervia; a exigência está em _fid_exigir.
-- Pontos: fid_movimentos é SOMENTE INCLUSÃO; fid_clientes.saldo é a soma, mantida por gatilho. Cada crédito leva o próprio
-- vence_em: mudar a validade na configuração não mexe nos pontos já ganhos. O uso consome primeiro o que vence antes.
-- Auditoria "fidelidade_*" sem nome nem telefone do cliente.

create table public.fid_empresas (
  id              bigint generated always as identity primary key,
  slug            text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and length(slug) between 3 and 40),
  nome            text not null check (length(btrim(nome)) between 2 and 80),
  programa        text not null default 'Cartão fidelidade' check (length(btrim(programa)) between 2 and 60),
  cor             text not null default '#107d9a' check (cor ~ '^#[0-9a-f]{6}$'),
  logo            text not null default '' check (logo = '' or (logo ~ '^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/=]+$' and length(logo) <= 150000)),
  whatsapp        text not null default '' check (whatsapp ~ '^(55[0-9]{10,11})?$'),
  regras          text not null default '' check (length(regras) <= 2000),
  boas_vindas     int not null default 20 check (boas_vindas between 0 and 100000),
  pontos_por_real numeric(8,2) not null default 1 check (pontos_por_real > 0 and pontos_por_real <= 1000),
  validade_meses  int check (validade_meses between 1 and 120),      -- vazio = não vencem
  gasta_pontos    boolean not null default true,                     -- true = o desconto consome os pontos; false = é por faixa
  aberto          boolean not null default false,                    -- cadastro pelo QR code
  ativo           boolean not null default true,
  criado_em       timestamptz not null default now()
);
create table public.fid_membros (
  empresa_id bigint not null references public.fid_empresas,
  user_id    uuid not null references auth.users on delete cascade,
  papel      text not null check (papel in ('gestor', 'atendente')),
  criado_em  timestamptz not null default now(),
  primary key (empresa_id, user_id)
);
create index fid_membros_user on public.fid_membros (user_id);
create table public.fid_faixas (
  id            bigint generated always as identity primary key,
  empresa_id    bigint not null references public.fid_empresas,
  pontos        int not null check (pontos between 1 and 10000000),
  tipo          text not null check (tipo in ('percentual', 'valor')),
  desconto      numeric(10,2) not null check (desconto > 0 and (tipo = 'valor' or desconto <= 100)),
  compra_minima numeric(12,2) not null default 0 check (compra_minima >= 0),
  ativo         boolean not null default true
);
create index fid_faixas_empresa on public.fid_faixas (empresa_id, pontos);
create table public.fid_clientes (
  id            bigint generated always as identity primary key,
  empresa_id    bigint not null references public.fid_empresas,
  nome          text not null check (length(nome) between 2 and 80),
  whatsapp      text check (whatsapp ~ '^55[0-9]{10,11}$'),           -- vazio só depois de excluir os dados
  nasc_dia      int check (nasc_dia between 1 and 31),
  nasc_mes      int check (nasc_mes between 1 and 12),
  cartao        text not null unique,                                -- número do cartão (QR que a equipe lê)
  codigo        text not null unique,                                -- segredo do link do cliente
  saldo         int not null default 0,
  novidades     boolean not null default false,
  novidades_em  timestamptz,
  aceite_em     timestamptz not null default now(),
  origem        text not null check (origem in ('qr', 'equipe')),
  ip            text,
  ativo         boolean not null default true,
  criado_em     timestamptz not null default now(),
  check ((nasc_dia is null) = (nasc_mes is null)),
  check (ativo = (whatsapp is not null)),
  unique (empresa_id, whatsapp),
  unique (id, empresa_id)
);
create index fid_clientes_criado on public.fid_clientes (empresa_id, criado_em);
create table public.fid_compras (
  id             bigint generated always as identity primary key,
  empresa_id     bigint not null references public.fid_empresas,
  cliente_id     bigint not null,
  chave          uuid not null unique,                               -- gerada na tela: reenvio não lança duas vezes
  valor          numeric(12,2) not null check (valor > 0),
  desconto       numeric(12,2) not null default 0 check (desconto >= 0 and desconto <= valor),
  desconto_texto text not null default '',
  pontos_ganhos  int not null,
  pontos_usados  int not null default 0,
  documento      text not null default '',
  user_id        uuid,
  user_nome      text not null default '',
  criado_em      timestamptz not null default now(),
  cancelada_em   timestamptz,
  cancelada_nome text,
  cancelada_motivo text,
  foreign key (cliente_id, empresa_id) references public.fid_clientes (id, empresa_id)
);
create index fid_compras_empresa on public.fid_compras (empresa_id, criado_em);
create index fid_compras_cliente on public.fid_compras (cliente_id, criado_em);
create table public.fid_movimentos (
  id         bigint generated always as identity primary key,
  empresa_id bigint not null references public.fid_empresas,
  cliente_id bigint not null,
  tipo       text not null check (tipo in ('boas_vindas', 'compra', 'resgate', 'ajuste', 'vencimento', 'cancelamento')),
  pontos     int not null check (pontos <> 0),
  vence_em   date,                                                   -- último dia de uso do crédito; vazio = não vence
  compra_id  bigint references public.fid_compras,
  cancela_id bigint unique references public.fid_movimentos,
  texto      text not null default '',
  user_id    uuid,
  user_nome  text not null default '',
  criado_em  timestamptz not null default now(),
  check ((tipo = 'cancelamento') = (cancela_id is not null)),
  foreign key (cliente_id, empresa_id) references public.fid_clientes (id, empresa_id)
);
create index fid_movimentos_cliente on public.fid_movimentos (cliente_id, id);
create index fid_movimentos_compra on public.fid_movimentos (compra_id);
create index fid_movimentos_vence on public.fid_movimentos (vence_em) where vence_em is not null;

do $$ declare t text; begin
  foreach t in array array['fid_empresas','fid_membros','fid_faixas','fid_clientes','fid_compras','fid_movimentos'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $$;

create or replace function public._fid_mov_gatilho() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op <> 'INSERT' then raise exception 'O extrato de pontos não pode ser alterado nem apagado.'; end if;
  update public.fid_clientes set saldo = saldo + new.pontos where id = new.cliente_id;
  return null;
end $$;
create trigger fid_mov_saldo after insert on public.fid_movimentos for each row execute function public._fid_mov_gatilho();
create trigger fid_mov_fixo before update or delete on public.fid_movimentos for each row execute function public._fid_mov_gatilho();

-- ---------------------------------------------------------------- apoio
create or replace function public._fid_hoje() returns date language sql stable set search_path = public as $$ select (now() at time zone 'America/Sao_Paulo')::date $$;
create or replace function public._fid_papel(p_empresa bigint) returns text
language sql stable security definer set search_path = public as $$
  select case when public.eh_admin() then 'admin' else (select m.papel from public.fid_membros m join public.fid_empresas e on e.id = m.empresa_id
    where m.empresa_id = p_empresa and m.user_id = auth.uid() and e.ativo) end
$$;
create or replace function public._fid_exigir(p_empresa bigint, p_gestor boolean default false) returns void
language plpgsql stable security definer set search_path = public as $$
declare v text := case when p_empresa is null then null else public._fid_papel(p_empresa) end;
begin
  if v is null then raise exception 'Seu login não tem acesso ao cartão fidelidade desta empresa.'; end if;
  if p_gestor and v = 'atendente' then raise exception 'Somente o gestor da empresa pode fazer isto.'; end if;
end $$;
create or replace function public._fid_auditar(p_acao text, p_empresa bigint, p_det jsonb) returns void
language sql security definer set search_path = public as $$
  select public.auditar('fidelidade_' || p_acao, null, jsonb_build_object('empresa', (select nome from public.fid_empresas where id = p_empresa)) || coalesce(p_det, '{}'))
$$;
create or replace function public._fid_eu() returns text language sql stable security definer set search_path = public as $$
  select coalesce((select coalesce(nullif(btrim(nome), ''), email) from public.perfis where user_id = auth.uid()), '') $$;
create or replace function public._fid_sem(p text) returns text language sql immutable set search_path = public as $$
  select translate(lower(coalesce(p, '')), 'áàâãäéèêëíìîïóòôõöúùûüçñ', 'aaaaaeeeeiiiiooooouuuucn') $$;
create or replace function public._fid_zap(p text) returns text language plpgsql immutable set search_path = public as $$
declare v text := regexp_replace(coalesce(p, ''), '\D', '', 'g');
begin
  if length(v) in (10, 11) then v := '55' || v; end if;
  if v !~ '^55[1-9][1-9][0-9]{8,9}$' then raise exception 'WhatsApp inválido: informe o DDD e o número.'; end if;
  return v;
end $$;
create or replace function public._fid_desc_texto(f public.fid_faixas) returns text language sql immutable set search_path = public as $$
  select case when f.tipo = 'percentual' then replace(trim_scale(f.desconto)::text, '.', ',') || '% de desconto'
    else 'R$ ' || replace(to_char(f.desconto, 'FM9999999990.00'), '.', ',') || ' de desconto' end $$;
create or replace function public._fid_vence(p_empresa bigint) returns date language sql stable security definer set search_path = public as $$
  select case when validade_meses is null then null else (public._fid_hoje() + make_interval(months => validade_meses))::date end from public.fid_empresas where id = p_empresa $$;

-- Créditos ainda com pontos por usar, do que vence primeiro para o último (movimento cancelado não conta)
create or replace function public._fid_restantes(p_cliente bigint) returns table (vence_em date, pontos bigint)
language sql stable security definer set search_path = public as $$
  with m as (select x.* from public.fid_movimentos x where x.cliente_id = p_cliente and x.tipo <> 'cancelamento'
      and not exists (select 1 from public.fid_movimentos c where c.cancela_id = x.id)),
  g as (select coalesce(-sum(m.pontos), 0) as usado from m where m.pontos < 0),
  c as (select m.vence_em, m.pontos, sum(m.pontos) over (order by m.vence_em nulls last, m.id) as ate from m where m.pontos > 0)
  select c.vence_em, sum(least(c.pontos, c.ate - g.usado)) from c, g where c.ate > g.usado group by c.vence_em order by c.vence_em nulls last
$$;
create or replace function public._fid_vencer(p_cliente bigint) returns void
language plpgsql security definer set search_path = public as $$
declare v_n bigint; v_e bigint;
begin
  select empresa_id into v_e from public.fid_clientes where id = p_cliente for update;
  select coalesce(sum(pontos), 0) into v_n from public._fid_restantes(p_cliente) where vence_em < public._fid_hoje();
  if v_n > 0 then insert into public.fid_movimentos (empresa_id, cliente_id, tipo, pontos, texto) values (v_e, p_cliente, 'vencimento', -v_n, 'Pontos vencidos'); end if;
end $$;
-- todo dia: baixa os pontos vencidos (qualquer leitura do cartão também baixa) e apaga o IP dos cadastros com mais de 90 dias
create or replace function public._fid_rotina() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select distinct m.cliente_id from public.fid_movimentos m join public.fid_clientes c on c.id = m.cliente_id where m.vence_em < public._fid_hoje() and c.saldo > 0 order by 1 loop
    perform public._fid_vencer(r.cliente_id); n := n + 1;
  end loop;
  update public.fid_clientes set ip = null where ip is not null and criado_em < now() - interval '90 days';
  return n;
end $$;

-- cria o cliente com os pontos de boas-vindas (usada pelo QR code e pela equipe)
create or replace function public._fid_criar(p_empresa public.fid_empresas, p jsonb, p_origem text, p_ip text) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_nome text := regexp_replace(btrim(coalesce(p ->> 'nome', '')), '\s+', ' ', 'g'); v_zap text; v_d int := nullif(p ->> 'dia', '')::int; v_m int := nullif(p ->> 'mes', '')::int;
        v_cartao text; v_h text; i int; v_nov boolean := coalesce((p ->> 'novidades')::boolean, false);
begin
  if length(v_nome) not between 2 and 80 then raise exception 'Escreva o nome.'; end if;
  v_zap := public._fid_zap(p ->> 'whatsapp');
  perform public._fid_nasc(v_d, v_m);
  loop
    v_h := md5(gen_random_uuid()::text); v_cartao := '';
    for i in 0 .. 7 loop v_cartao := v_cartao || substr('ABCDEFGHJKMNPQRSTUVWXYZ23456789', 1 + (('x' || substr(v_h, 1 + i * 4, 4))::bit(16)::int % 31), 1); end loop;
    exit when not exists (select 1 from public.fid_clientes where cartao = v_cartao);
  end loop;
  insert into public.fid_clientes (empresa_id, nome, whatsapp, nasc_dia, nasc_mes, cartao, codigo, novidades, novidades_em, origem, ip)
  values (p_empresa.id, v_nome, v_zap, v_d, v_m, v_cartao, replace(gen_random_uuid()::text, '-', ''), v_nov, case when v_nov then now() end, p_origem, p_ip) returning id into v_id;
  if p_empresa.boas_vindas > 0 then
    insert into public.fid_movimentos (empresa_id, cliente_id, tipo, pontos, vence_em, texto, user_id, user_nome)
    values (p_empresa.id, v_id, 'boas_vindas', p_empresa.boas_vindas, public._fid_vence(p_empresa.id), 'Boas-vindas', auth.uid(), public._fid_eu());
  end if;
  perform public._fid_auditar('cliente_cadastrado', p_empresa.id, jsonb_build_object('cliente', v_id, 'origem', p_origem, 'pontos', p_empresa.boas_vindas));
  return v_id;
end $$;
create or replace function public._fid_nasc(p_dia int, p_mes int) returns void language plpgsql immutable set search_path = public as $$
begin
  if (p_dia is null) <> (p_mes is null) then raise exception 'Aniversário: informe o dia e o mês, ou deixe os dois vazios.'; end if;
  if p_dia is not null and (p_mes not between 1 and 12 or p_dia not between 1 and (array[31,29,31,30,31,30,31,31,30,31,30,31])[p_mes]) then raise exception 'Aniversário inválido.'; end if;
end $$;

-- ---------------------------------------------------------------- página pública (sem login)
create or replace function public._fid_publica(e public.fid_empresas) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('slug', e.slug, 'nome', e.nome, 'programa', e.programa, 'cor', e.cor, 'logo', e.logo, 'whatsapp', e.whatsapp, 'regras', e.regras,
    'boas_vindas', e.boas_vindas, 'pontos_por_real', e.pontos_por_real, 'validade_meses', e.validade_meses, 'gasta_pontos', e.gasta_pontos, 'aberto', e.aberto,
    'faixas', coalesce((select jsonb_agg(jsonb_build_object('pontos', f.pontos, 'texto', public._fid_desc_texto(f), 'compra_minima', f.compra_minima) order by f.pontos, f.id)
      from public.fid_faixas f where f.empresa_id = e.id and f.ativo), '[]'))
$$;
create or replace function public.fid_publico(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select case when e.aberto then public._fid_publica(e) else jsonb_build_object('nome', e.nome, 'programa', e.programa, 'cor', e.cor, 'logo', e.logo, 'aberto', false) end
  from public.fid_empresas e where e.slug = lower(p_slug) and e.ativo
$$;
create or replace function public.fid_cadastrar(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.fid_empresas; v_h jsonb := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb; v_ip text; v_id bigint;
begin
  if coalesce(p ->> 'site', '') <> '' then return jsonb_build_object('ok', true); end if;       -- campo escondido (robô)
  select * into e from public.fid_empresas where slug = lower(p ->> 'empresa') and ativo and aberto;
  if not found then raise exception 'O cadastro pelo QR code está fechado no momento.'; end if;
  if (p ->> 'aceite') is distinct from 'true' then raise exception 'Marque que você aceita participar e que leu as regras.'; end if;
  v_ip := coalesce(v_h ->> 'cf-connecting-ip', v_h ->> 'x-real-ip', nullif(btrim(split_part(v_h ->> 'x-forwarded-for', ',', 1)), ''));
  perform pg_advisory_xact_lock(hashtext('fid'), e.id::int);
  -- limite folgado: numa loja, vários clientes usam o mesmo Wi-Fi
  if v_ip is not null and (select count(*) from public.fid_clientes where empresa_id = e.id and ip = v_ip and criado_em > now() - interval '1 hour') >= 40 then
    raise exception 'Muitos cadastros nesta rede agora. Peça para a equipe da loja fazer o seu.';
  end if;
  if exists (select 1 from public.fid_clientes where empresa_id = e.id and whatsapp = public._fid_zap(p ->> 'whatsapp')) then return jsonb_build_object('ja', true); end if;
  v_id := public._fid_criar(e, p, 'qr', v_ip);
  return (select jsonb_build_object('ok', true, 'codigo', codigo) from public.fid_clientes where id = v_id);
end $$;
create or replace function public._fid_extrato(p_cliente bigint, p_equipe boolean) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x.j order by x.id desc), '[]') from (select m.id, jsonb_build_object('tipo', m.tipo, 'pontos', m.pontos, 'em', m.criado_em, 'vence_em', m.vence_em, 'texto', m.texto)
    || case when p_equipe then jsonb_build_object('por', m.user_nome) else '{}'::jsonb end as j
    from public.fid_movimentos m where m.cliente_id = p_cliente order by m.id desc limit 60) x
$$;
create or replace function public.fid_cartao(p_codigo text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.fid_clientes; e public.fid_empresas;
begin
  select * into c from public.fid_clientes where codigo = p_codigo and ativo;
  if not found then return null; end if;
  select * into e from public.fid_empresas where id = c.empresa_id and ativo;
  if not found then return null; end if;
  perform public._fid_vencer(c.id);
  return jsonb_build_object('empresa', public._fid_publica(e), 'nome', c.nome, 'cartao', c.cartao, 'novidades', c.novidades,
    'saldo', (select saldo from public.fid_clientes where id = c.id),
    'vence', (select jsonb_build_object('em', r.vence_em, 'pontos', r.pontos) from public._fid_restantes(c.id) r where r.vence_em is not null order by r.vence_em limit 1),
    'extrato', public._fid_extrato(c.id, false));
end $$;
create or replace function public.fid_novidades(p_codigo text, p_quer boolean) returns void
language plpgsql security definer set search_path = public as $$
declare c public.fid_clientes;
begin
  select * into c from public.fid_clientes where codigo = p_codigo and ativo;
  if not found then raise exception 'Cartão não encontrado.'; end if;
  if c.novidades is distinct from coalesce(p_quer, false) then
    update public.fid_clientes set novidades = coalesce(p_quer, false), novidades_em = now() where id = c.id;
    perform public._fid_auditar('novidades', c.empresa_id, jsonb_build_object('cliente', c.id, 'autoriza', coalesce(p_quer, false)));
  end if;
end $$;

-- ---------------------------------------------------------------- equipe da empresa
create or replace function public.fid_empresas_ler() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(e) || jsonb_build_object('papel', public._fid_papel(e.id),
    'faixas', coalesce((select jsonb_agg(to_jsonb(f) || jsonb_build_object('texto', public._fid_desc_texto(f)) order by f.pontos, f.id) from public.fid_faixas f where f.empresa_id = e.id), '[]')) order by e.nome, e.id), '[]')
  from public.fid_empresas e where public._fid_papel(e.id) is not null
$$;
create or replace function public._fid_resumo_cliente(c public.fid_clientes) returns jsonb language sql stable set search_path = public as $$
  select jsonb_build_object('id', c.id, 'nome', c.nome, 'whatsapp', c.whatsapp, 'cartao', c.cartao, 'saldo', c.saldo, 'criado_em', c.criado_em, 'origem', c.origem) $$;
create or replace function public.fid_buscar(p_empresa bigint, p_q text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare q text := public._fid_sem(btrim(p_q)); d text := regexp_replace(coalesce(p_q, ''), '\D', '', 'g');
begin
  perform public._fid_exigir(p_empresa);
  if length(q) < 3 then return '[]'; end if;
  return coalesce((select jsonb_agg(public._fid_resumo_cliente(x) order by x.nome, x.id) from (select * from public.fid_clientes c where c.empresa_id = p_empresa and c.ativo
    and (strpos(public._fid_sem(c.nome), q) > 0 or upper(q) = c.cartao or (length(d) >= 4 and strpos(c.whatsapp, d) > 0)) order by c.nome, c.id limit 12) x), '[]');
end $$;
create or replace function public.fid_recentes(p_empresa bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public._fid_exigir(p_empresa);
  return coalesce((select jsonb_agg(public._fid_resumo_cliente(x) order by x.id desc) from (select * from public.fid_clientes c where c.empresa_id = p_empresa and c.ativo
    and c.criado_em > now() - interval '2 hours' order by c.id desc limit 6) x), '[]');
end $$;
-- p_cartao (número do cartão lido no QR) ou p_id
create or replace function public.fid_cliente(p_empresa bigint, p_id bigint, p_cartao text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.fid_clientes;
begin
  perform public._fid_exigir(p_empresa);
  select * into c from public.fid_clientes where empresa_id = p_empresa and ativo and (id = p_id or (p_id is null and cartao = upper(btrim(p_cartao))));
  if not found then raise exception 'Cartão não encontrado nesta empresa.'; end if;
  perform public._fid_vencer(c.id);
  select * into c from public.fid_clientes where id = c.id;
  return public._fid_resumo_cliente(c) || jsonb_build_object('codigo', c.codigo, 'dia', c.nasc_dia, 'mes', c.nasc_mes, 'novidades', c.novidades, 'extrato', public._fid_extrato(c.id, true),
    'vence', (select jsonb_build_object('em', r.vence_em, 'pontos', r.pontos) from public._fid_restantes(c.id) r where r.vence_em is not null order by r.vence_em limit 1),
    'compras', coalesce((select jsonb_agg(x.j order by x.id desc) from (select k.id, jsonb_build_object('id', k.id, 'valor', k.valor, 'desconto', k.desconto, 'desconto_texto', k.desconto_texto, 'ganhos', k.pontos_ganhos,
      'usados', k.pontos_usados, 'documento', k.documento, 'por', k.user_nome, 'em', k.criado_em, 'cancelada', k.cancelada_em is not null, 'motivo', k.cancelada_motivo,
      'pode_cancelar', k.cancelada_em is null and (public._fid_papel(p_empresa) <> 'atendente' or (k.user_id = auth.uid() and (k.criado_em at time zone 'America/Sao_Paulo')::date = public._fid_hoje()))) as j
      from public.fid_compras k where k.cliente_id = c.id order by k.id desc limit 30) x), '[]'));
end $$;
create or replace function public.fid_cliente_salvar(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint := (p ->> 'id')::bigint; e public.fid_empresas; a public.fid_clientes; v_zap text; v_nome text := regexp_replace(btrim(coalesce(p ->> 'nome', '')), '\s+', ' ', 'g');
        v_d int := nullif(p ->> 'dia', '')::int; v_m int := nullif(p ->> 'mes', '')::int; v_campos text[] := '{}';
begin
  perform public._fid_exigir((p ->> 'empresa_id')::bigint);
  select * into e from public.fid_empresas where id = (p ->> 'empresa_id')::bigint;
  v_zap := public._fid_zap(p ->> 'whatsapp');
  perform pg_advisory_xact_lock(hashtext('fid'), e.id::int);
  if exists (select 1 from public.fid_clientes where empresa_id = e.id and whatsapp = v_zap and id is distinct from v_id) then raise exception 'Já existe um cartão com este WhatsApp. Busque pelo número.'; end if;
  if v_id is null then
    if (p ->> 'aceite') is distinct from 'true' then raise exception 'Confirme que o cliente aceitou participar.'; end if;
    return public._fid_criar(e, p, 'equipe', null);
  end if;
  select * into a from public.fid_clientes where id = v_id and empresa_id = e.id and ativo for update;
  if not found then raise exception 'Cartão não encontrado nesta empresa.'; end if;
  if length(v_nome) not between 2 and 80 then raise exception 'Escreva o nome.'; end if;
  perform public._fid_nasc(v_d, v_m);
  update public.fid_clientes set nome = v_nome, whatsapp = v_zap, nasc_dia = v_d, nasc_mes = v_m where id = v_id;
  if a.nome <> v_nome then v_campos := v_campos || 'nome'::text; end if;
  if a.whatsapp <> v_zap then v_campos := v_campos || 'whatsapp'::text; end if;
  if (a.nasc_dia, a.nasc_mes) is distinct from (v_d, v_m) then v_campos := v_campos || 'aniversario'::text; end if;
  if v_campos <> '{}' then perform public._fid_auditar('cliente_alterado', e.id, jsonb_build_object('cliente', v_id, 'campos', v_campos)); end if;
  return v_id;
end $$;

-- Lança a compra: desconto (faixa opcional) + pontos sobre o valor PAGO, tudo junto. "pago" e "ganhos" são o que a tela
-- mostrou ao cliente: se as regras mudaram no meio, recusa em vez de cobrar diferente.
create or replace function public.fid_compra(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.fid_empresas; c public.fid_clientes; f public.fid_faixas; k public.fid_compras; v_valor numeric := round((p ->> 'valor')::numeric, 2); v_desc numeric := 0; v_txt text := '';
        v_usa int := 0; v_ganha int; v_eu text := public._fid_eu(); v_chave uuid := (p ->> 'chave')::uuid;
begin
  perform public._fid_exigir((p ->> 'empresa_id')::bigint);
  select * into e from public.fid_empresas where id = (p ->> 'empresa_id')::bigint;
  select * into c from public.fid_clientes where id = (p ->> 'cliente_id')::bigint and empresa_id = e.id and ativo for update;
  if not found then raise exception 'Cartão não encontrado nesta empresa.'; end if;
  if v_chave is null then raise exception 'Compra sem identificação. Atualize a página.'; end if;
  select * into k from public.fid_compras where chave = v_chave;
  if found then
    if k.cliente_id <> c.id then raise exception 'Compra já lançada em outro cartão. Atualize a página.'; end if;
  else
    if v_valor is null or v_valor <= 0 or v_valor > 1000000 then raise exception 'Informe o valor da compra.'; end if;
    perform public._fid_vencer(c.id);
    select * into c from public.fid_clientes where id = c.id;
    if nullif(p ->> 'faixa_id', '') is not null then
      select * into f from public.fid_faixas where id = (p ->> 'faixa_id')::bigint and empresa_id = e.id and ativo;
      if not found then raise exception 'Este desconto não existe mais. Abra o cartão de novo.'; end if;
      if c.saldo < f.pontos then raise exception 'Faltam pontos para este desconto.'; end if;
      if v_valor < f.compra_minima then raise exception 'Este desconto vale para compras a partir de R$ %.', replace(f.compra_minima::text, '.', ','); end if;
      v_desc := case when f.tipo = 'percentual' then round(v_valor * f.desconto / 100, 2) else least(f.desconto, v_valor) end;
      v_txt := public._fid_desc_texto(f); v_usa := case when e.gasta_pontos then f.pontos else 0 end;
    end if;
    v_ganha := floor((v_valor - v_desc) * e.pontos_por_real);
    if (p ? 'pago' and (p ->> 'pago')::numeric <> v_valor - v_desc) or (p ? 'ganhos' and (p ->> 'ganhos')::int <> v_ganha) then
      raise exception 'As regras do cartão mudaram agora. Abra o cartão de novo e confira o valor.'; end if;
    insert into public.fid_compras (empresa_id, cliente_id, chave, valor, desconto, desconto_texto, pontos_ganhos, pontos_usados, documento, user_id, user_nome)
    values (e.id, c.id, v_chave, v_valor, v_desc, v_txt, v_ganha, v_usa, left(btrim(coalesce(p ->> 'documento', '')), 40), auth.uid(), v_eu) returning * into k;
    if v_usa > 0 then insert into public.fid_movimentos (empresa_id, cliente_id, tipo, pontos, compra_id, texto, user_id, user_nome) values (e.id, c.id, 'resgate', -v_usa, k.id, v_txt, auth.uid(), v_eu); end if;
    if v_ganha > 0 then insert into public.fid_movimentos (empresa_id, cliente_id, tipo, pontos, vence_em, compra_id, texto, user_id, user_nome)
      values (e.id, c.id, 'compra', v_ganha, public._fid_vence(e.id), k.id, 'Compra', auth.uid(), v_eu); end if;
    perform public._fid_auditar('compra', e.id, jsonb_build_object('compra', k.id, 'cliente', c.id, 'valor', v_valor, 'desconto', v_desc, 'ganhos', v_ganha, 'usados', v_usa));
  end if;
  return jsonb_build_object('id', k.id, 'valor', k.valor, 'desconto', k.desconto, 'pago', k.valor - k.desconto, 'ganhos', k.pontos_ganhos, 'usados', k.pontos_usados,
    'saldo', (select saldo from public.fid_clientes where id = c.id));
end $$;
create or replace function public.fid_compra_cancelar(p_id bigint, p_motivo text) returns int
language plpgsql security definer set search_path = public as $$
declare k public.fid_compras; v_mot text := left(btrim(coalesce(p_motivo, '')), 200); m public.fid_movimentos; v_eu text := public._fid_eu(); v_s int;
begin
  select * into k from public.fid_compras where id = p_id;
  perform public._fid_exigir(k.empresa_id);
  if public._fid_papel(k.empresa_id) = 'atendente' and (k.user_id is distinct from auth.uid() or (k.criado_em at time zone 'America/Sao_Paulo')::date <> public._fid_hoje()) then
    raise exception 'Você cancela só as compras que lançou hoje. Peça ao gestor.'; end if;
  if length(v_mot) < 5 then raise exception 'Escreva o motivo do cancelamento.'; end if;
  perform public._fid_vencer(k.cliente_id);                           -- também trava a linha do cliente
  select * into k from public.fid_compras where id = p_id for update;
  if k.cancelada_em is not null then raise exception 'Esta compra já foi cancelada.'; end if;
  if exists (select 1 from public.fid_movimentos where compra_id = k.id and pontos > 0 and tipo = 'compra' and vence_em < public._fid_hoje()) then
    raise exception 'Os pontos desta compra já venceram. Use o ajuste de pontos, se precisar.'; end if;
  for m in select * from public.fid_movimentos where compra_id = k.id and tipo in ('compra', 'resgate') order by id loop
    insert into public.fid_movimentos (empresa_id, cliente_id, tipo, pontos, compra_id, cancela_id, texto, user_id, user_nome)
    values (k.empresa_id, k.cliente_id, 'cancelamento', -m.pontos, k.id, m.id, case when m.tipo = 'compra' then 'Compra cancelada' else 'Desconto cancelado: pontos devolvidos' end, auth.uid(), v_eu);
  end loop;
  update public.fid_compras set cancelada_em = now(), cancelada_nome = v_eu, cancelada_motivo = v_mot where id = k.id;
  select saldo into v_s from public.fid_clientes where id = k.cliente_id;
  perform public._fid_auditar('compra_cancelada', k.empresa_id, jsonb_build_object('compra', k.id, 'cliente', k.cliente_id, 'valor', k.valor, 'motivo', v_mot, 'saldo', v_s));
  return v_s;
end $$;

-- ---------------------------------------------------------------- gestor
create or replace function public.fid_ajustar(p_cliente bigint, p_pontos int, p_motivo text) returns int
language plpgsql security definer set search_path = public as $$
declare c public.fid_clientes; v_mot text := left(btrim(coalesce(p_motivo, '')), 200);
begin
  select * into c from public.fid_clientes where id = p_cliente and ativo;
  perform public._fid_exigir(c.empresa_id, true);
  if coalesce(p_pontos, 0) = 0 or abs(p_pontos) > 1000000 then raise exception 'Informe quantos pontos acrescentar ou retirar.'; end if;
  if length(v_mot) < 5 then raise exception 'Escreva o motivo do ajuste.'; end if;
  perform public._fid_vencer(c.id);
  select * into c from public.fid_clientes where id = c.id;
  if p_pontos < 0 and c.saldo + p_pontos < 0 then raise exception 'O cliente tem só % pontos.', c.saldo; end if;
  insert into public.fid_movimentos (empresa_id, cliente_id, tipo, pontos, vence_em, texto, user_id, user_nome)
  values (c.empresa_id, c.id, 'ajuste', p_pontos, case when p_pontos > 0 then public._fid_vence(c.empresa_id) end, v_mot, auth.uid(), public._fid_eu());
  perform public._fid_auditar('ajuste', c.empresa_id, jsonb_build_object('cliente', c.id, 'pontos', p_pontos, 'motivo', v_mot));
  return c.saldo + p_pontos;
end $$;
create or replace function public.fid_cliente_link_novo(p_cliente bigint) returns text
language plpgsql security definer set search_path = public as $$
declare c public.fid_clientes; v text := replace(gen_random_uuid()::text, '-', '');
begin
  select * into c from public.fid_clientes where id = p_cliente and ativo;
  perform public._fid_exigir(c.empresa_id, true);
  update public.fid_clientes set codigo = v where id = c.id;
  perform public._fid_auditar('link_trocado', c.empresa_id, jsonb_build_object('cliente', c.id));
  return v;
end $$;
-- pedido do cliente (LGPD): apaga nome, WhatsApp, aniversário e IP e invalida o link; os lançamentos ficam sem identificação
create or replace function public.fid_cliente_excluir(p_cliente bigint) returns void
language plpgsql security definer set search_path = public as $$
declare c public.fid_clientes;
begin
  select * into c from public.fid_clientes where id = p_cliente and ativo;
  perform public._fid_exigir(c.empresa_id, true);
  perform public._fid_vencer(c.id);
  select * into c from public.fid_clientes where id = c.id;
  if c.saldo <> 0 then insert into public.fid_movimentos (empresa_id, cliente_id, tipo, pontos, texto, user_id, user_nome) values (c.empresa_id, c.id, 'ajuste', -c.saldo, 'Cliente saiu do programa', auth.uid(), public._fid_eu()); end if;
  update public.fid_clientes set nome = 'Cliente excluído', whatsapp = null, nasc_dia = null, nasc_mes = null, ip = null, novidades = false, ativo = false, codigo = replace(gen_random_uuid()::text, '-', '') where id = c.id;
  perform public._fid_auditar('cliente_excluido', c.empresa_id, jsonb_build_object('cliente', c.id, 'saldo', c.saldo));
end $$;
-- p_filtro: todos | desconto (já alcançou alguma faixa) | aniversario (deste mês) | sumidos (90 dias sem comprar)
create or replace function public.fid_clientes_ler(p_empresa bigint, p_filtro text default 'todos', p_busca text default '', p_pular int default 0, p_limite int default 50) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare q text := public._fid_sem(btrim(p_busca)); d text := regexp_replace(coalesce(p_busca, ''), '\D', '', 'g'); v_min int; v_tot int; v jsonb;
begin
  perform public._fid_exigir(p_empresa, true);
  select min(pontos) into v_min from public.fid_faixas where empresa_id = p_empresa and ativo;
  with k as (select cliente_id, count(*) as n, sum(valor - desconto) as gasto, max(criado_em) as ultima from public.fid_compras where empresa_id = p_empresa and cancelada_em is null group by cliente_id),
  x as (select c.*, coalesce(k.n, 0) as n, coalesce(k.gasto, 0) as gasto, k.ultima from public.fid_clientes c left join k on k.cliente_id = c.id
    where c.empresa_id = p_empresa and c.ativo and (q = '' or strpos(public._fid_sem(c.nome), q) > 0 or upper(q) = c.cartao or (length(d) >= 4 and strpos(c.whatsapp, d) > 0))
      and case p_filtro when 'desconto' then c.saldo >= v_min when 'aniversario' then c.nasc_mes = extract(month from public._fid_hoje())
        when 'sumidos' then coalesce(k.ultima, c.criado_em) < now() - interval '90 days' else true end),
  pg as (select * from x order by case when p_filtro = 'aniversario' then nasc_dia end, public._fid_sem(nome), id offset greatest(p_pular, 0) limit least(greatest(p_limite, 1), 1000))
  select (select count(*) from x), coalesce((select jsonb_agg(public._fid_resumo_cliente(c) || jsonb_build_object('dia', pg.nasc_dia, 'mes', pg.nasc_mes, 'novidades', pg.novidades, 'compras', pg.n, 'gasto', pg.gasto, 'ultima', pg.ultima)
      order by case when p_filtro = 'aniversario' then pg.nasc_dia end, public._fid_sem(pg.nome), pg.id) from pg join public.fid_clientes c on c.id = pg.id), '[]') into v_tot, v;
  return jsonb_build_object('total', v_tot, 'clientes', v);
end $$;
create or replace function public.fid_resumo(p_empresa bigint, p_de date, p_ate date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare a timestamptz := p_de::timestamp at time zone 'America/Sao_Paulo'; b timestamptz := (p_ate + 1)::timestamp at time zone 'America/Sao_Paulo';
begin
  perform public._fid_exigir(p_empresa, true);
  return (select jsonb_build_object(
    'clientes', (select count(*) from public.fid_clientes where empresa_id = p_empresa and ativo),
    'novos', (select count(*) from public.fid_clientes where empresa_id = p_empresa and ativo and criado_em >= a and criado_em < b),
    'pontos_abertos', (select coalesce(sum(greatest(saldo, 0)), 0) from public.fid_clientes where empresa_id = p_empresa and ativo),
    'compras', count(*), 'valor', coalesce(sum(valor - desconto), 0), 'desconto', coalesce(sum(desconto), 0), 'com_desconto', count(*) filter (where desconto > 0),
    'ganhos', coalesce(sum(pontos_ganhos), 0), 'usados', coalesce(sum(pontos_usados), 0), 'compraram', count(distinct cliente_id),
    'voltaram', (select count(*) from (select cliente_id from public.fid_compras where empresa_id = p_empresa and cancelada_em is null and criado_em < b group by cliente_id having count(*) > 1 and max(criado_em) >= a) z),
    'equipe', coalesce((select jsonb_agg(to_jsonb(z) order by z.valor desc, z.nome) from (select user_nome as nome, count(*) as compras, sum(valor - desconto) as valor, sum(desconto) as desconto
       from public.fid_compras where empresa_id = p_empresa and cancelada_em is null and criado_em >= a and criado_em < b group by user_id, user_nome) z), '[]'))
    from public.fid_compras where empresa_id = p_empresa and cancelada_em is null and criado_em >= a and criado_em < b);
end $$;
create or replace function public.fid_config_salvar(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_e bigint := (p ->> 'empresa_id')::bigint; a public.fid_empresas; d public.fid_empresas;
begin
  perform public._fid_exigir(v_e, true);
  select * into a from public.fid_empresas where id = v_e for update;
  if p ? 'nome' and length(btrim(p ->> 'nome')) not between 2 and 80 then raise exception 'Informe o nome da empresa.'; end if;
  if p ? 'programa' and length(btrim(p ->> 'programa')) not between 2 and 60 then raise exception 'Informe o nome do cartão.'; end if;
  if p ? 'pontos_por_real' and not coalesce((p ->> 'pontos_por_real')::numeric between 0.01 and 1000, false) then raise exception 'Pontos por real: informe um número de 0,01 a 1000.'; end if;
  if p ? 'boas_vindas' and not coalesce((p ->> 'boas_vindas')::int between 0 and 100000, false) then raise exception 'Pontos de boas-vindas: informe de 0 a 100000.'; end if;
  if p ? 'validade_meses' and (p ->> 'validade_meses')::int not between 1 and 120 then raise exception 'Validade: de 1 a 120 meses, ou vazio para não vencer.'; end if;
  if length(p ->> 'logo') > 150000 then raise exception 'A imagem do logo ficou grande demais.'; end if;
  update public.fid_empresas set nome = btrim(coalesce(p ->> 'nome', nome)), programa = btrim(coalesce(p ->> 'programa', programa)), cor = lower(coalesce(p ->> 'cor', cor)), logo = coalesce(p ->> 'logo', logo),
    whatsapp = case when not p ? 'whatsapp' then whatsapp when btrim(coalesce(p ->> 'whatsapp', '')) = '' then '' else public._fid_zap(p ->> 'whatsapp') end,
    regras = left(btrim(coalesce(p ->> 'regras', regras)), 2000), boas_vindas = coalesce((p ->> 'boas_vindas')::int, boas_vindas), pontos_por_real = coalesce((p ->> 'pontos_por_real')::numeric, pontos_por_real),
    validade_meses = case when p ? 'validade_meses' then (p ->> 'validade_meses')::int else validade_meses end, gasta_pontos = coalesce((p ->> 'gasta_pontos')::boolean, gasta_pontos),
    aberto = coalesce((p ->> 'aberto')::boolean, aberto) where id = v_e returning * into d;
  if d.aberto and not exists (select 1 from public.fid_faixas where empresa_id = v_e and ativo) then raise exception 'Cadastre pelo menos um desconto antes de abrir o cadastro pelo QR code.'; end if;
  perform public._fid_auditar('config_alterada', v_e, jsonb_build_object('antes', to_jsonb(a) - 'logo', 'depois', to_jsonb(d) - 'logo', 'logo_trocado', a.logo <> d.logo));
end $$;
create or replace function public.fid_faixa_salvar(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint := (p ->> 'id')::bigint; v_e bigint := (p ->> 'empresa_id')::bigint; v_antes jsonb; v_at boolean := coalesce((p ->> 'ativo')::boolean, true); v_d numeric := (p ->> 'desconto')::numeric; v_p int := (p ->> 'pontos')::int;
begin
  if v_id is not null then select empresa_id, to_jsonb(f) into v_e, v_antes from public.fid_faixas f where id = v_id; end if;
  perform public._fid_exigir(v_e, true);
  if not coalesce(v_p between 1 and 10000000, false) then raise exception 'Informe quantos pontos o cliente precisa ter.'; end if;
  if (p ->> 'tipo') is null or (p ->> 'tipo') not in ('percentual', 'valor') then raise exception 'Escolha desconto em %% ou em R$.'; end if;
  if not coalesce(v_d > 0 and v_d <= case when p ->> 'tipo' = 'percentual' then 100 else 1000000 end, false) then raise exception 'Informe o desconto.'; end if;
  if v_id is null then
    insert into public.fid_faixas (empresa_id, pontos, tipo, desconto, compra_minima) values (v_e, v_p, p ->> 'tipo', v_d, coalesce((p ->> 'compra_minima')::numeric, 0)) returning id into v_id;
  else
    perform 1 from public.fid_empresas where id = v_e for update;
    update public.fid_faixas set pontos = v_p, tipo = p ->> 'tipo', desconto = v_d, compra_minima = coalesce((p ->> 'compra_minima')::numeric, 0), ativo = v_at where id = v_id;
    if not exists (select 1 from public.fid_faixas where empresa_id = v_e and ativo) and (select aberto from public.fid_empresas where id = v_e) then
      raise exception 'O cadastro está aberto: mantenha pelo menos um desconto ativo.'; end if;
  end if;
  perform public._fid_auditar('desconto_salvo', v_e, jsonb_build_object('antes', v_antes, 'depois', (select to_jsonb(f) from public.fid_faixas f where id = v_id)));
  return v_id;
end $$;

-- ---------------------------------------------------------------- só a equipe Nervia: empresas e quem usa
create or replace function public.fid_empresa_salvar(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint := (p ->> 'id')::bigint; v_slug text := lower(btrim(coalesce(p ->> 'slug', '')));
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia cadastra empresas.'; end if;
  if v_id is null then
    if v_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or length(v_slug) not between 3 and 40 then raise exception 'Endereço do link inválido: use letras minúsculas, números e hífen.'; end if;
    if exists (select 1 from public.fid_empresas where slug = v_slug) then raise exception 'Já existe uma empresa com este endereço de link.'; end if;
    if length(btrim(coalesce(p ->> 'nome', ''))) not between 2 and 80 then raise exception 'Informe o nome da empresa.'; end if;
    insert into public.fid_empresas (slug, nome) values (v_slug, btrim(p ->> 'nome')) returning id into v_id;
  else
    update public.fid_empresas set ativo = coalesce((p ->> 'ativo')::boolean, ativo) where id = v_id;
  end if;
  perform public._fid_auditar('empresa_salva', v_id, p);
  return v_id;
end $$;
create or replace function public.fid_membros_ler(p_empresa bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia vê os acessos.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('email', p.email, 'nome', p.nome, 'papel', m.papel) order by m.papel desc, p.email)
    from public.fid_membros m join public.perfis p using (user_id) where m.empresa_id = p_empresa), '[]');
end $$;
-- papel vazio = retira
create or replace function public.fid_membro_salvar(p_empresa bigint, p_email text, p_papel text) returns void
language plpgsql security definer set search_path = public as $$
declare v_u uuid; v_antes text;
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia define os acessos.'; end if;
  select user_id into v_u from public.perfis where lower(email) = lower(btrim(p_email));
  if v_u is null then raise exception 'Não há login com este e-mail. Crie antes em Administração → Logins.'; end if;
  if not exists (select 1 from public.fid_empresas where id = p_empresa) then raise exception 'Empresa não encontrada.'; end if;
  select papel into v_antes from public.fid_membros where empresa_id = p_empresa and user_id = v_u;
  if coalesce(p_papel, '') = '' then
    delete from public.fid_membros where empresa_id = p_empresa and user_id = v_u;
    if not exists (select 1 from public.fid_membros where user_id = v_u) then delete from public.app_acessos where user_id = v_u and app_id = 'fidelidade'; end if;
  elsif p_papel in ('gestor', 'atendente') then
    insert into public.fid_membros (empresa_id, user_id, papel) values (p_empresa, v_u, p_papel) on conflict (empresa_id, user_id) do update set papel = excluded.papel;
    insert into public.app_acessos (user_id, app_id) values (v_u, 'fidelidade') on conflict do nothing;
  else raise exception 'Papel inválido.'; end if;
  perform public._fid_auditar('acesso', p_empresa, jsonb_build_object('login', p_email, 'antes', v_antes, 'depois', nullif(p_papel, '')));
end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as r, p.proname as n from pg_proc p where p.pronamespace = 'public'::regnamespace and (p.proname like 'fid\_%' or p.proname like '\_fid\_%') loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.r);
    if f.n in ('fid_publico', 'fid_cadastrar', 'fid_cartao', 'fid_novidades') then execute format('grant execute on function %s to anon, authenticated', f.r);
    elsif f.n like 'fid\_%' then execute format('grant execute on function %s to authenticated', f.r); end if;
  end loop;
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('fidelidade-rotina', '7 3 * * *', $c$select public._fid_rotina()$c$);      -- 00h07 de Brasília
  end if;
end $$;

-- ---------------------------------------------------------------- app e primeiras empresas
-- Fora da vitrine (oculto) até o Marco testar. Linum: 20 pontos de boas-vindas (pedido dele); ela define os pontos por
-- real e os descontos, por isso nasce com o cadastro FECHADO. "Loja de Teste" já vem aberta, com valores de exemplo.
insert into public.apps (id, nome, descricao, url, icone, ordem, ativo, situacao, demo_url)
values ('fidelidade', 'NVFidelidade', 'Cartão fidelidade digital: o cliente se cadastra pelo QR code, ganha pontos a cada compra e troca por descontos.', '/apps/fidelidade/', 'FI', 76, true, 'oculto', '')
on conflict (id) do update set url = excluded.url, ativo = true;
update public.apps set cartao_url = '/apps/fidelidade/ajuda/cartao.html', manual_url = '/apps/fidelidade/ajuda/manual.html' where id = 'fidelidade';
insert into public.fid_empresas (slug, nome, programa) values ('linum', 'LINUM', 'Cartão fidelidade LINUM');
with e as (insert into public.fid_empresas (slug, nome, programa, validade_meses, aberto) values ('teste', 'Loja de Teste', 'Clube Loja de Teste', 12, true) returning id)
insert into public.fid_faixas (empresa_id, pontos, tipo, desconto) select e.id, x.p, 'percentual', x.d from e, (values (200, 5), (500, 10), (1000, 15)) x(p, d);

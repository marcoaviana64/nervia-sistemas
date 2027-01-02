-- Testes do esquema: gravar_nota, RLS por CNPJ, Vault, travas, colunas protegidas.
\set ON_ERROR_STOP on
\set QUIET on
\pset tuples_only on
\pset format unaligned
create or replace function pg_temp.ok(cond boolean, nome text) returns void language plpgsql as $$
begin if not coalesce(cond, false) then raise exception 'FALHOU: %', nome; end if; raise notice 'ok  %', nome; end $$;

-- usuários: admin, cliente Linum, cliente sem acesso
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-00000000000a', 'marco@nervia.com.br'),
  ('00000000-0000-0000-0000-00000000000b', 'financeiro@linum.com.br'),
  ('00000000-0000-0000-0000-00000000000c', 'outro@x.com');
update perfis set admin = true where email = 'marco@nervia.com.br';
select pg_temp.ok((select count(*) = 3 from perfis), 'trigger cria perfil para cada usuário');

insert into nf_empresas (cnpj, nome) values ('11111111000111', 'Nervia'), ('22222222000122', 'Linum');
insert into nf_acessos values ('00000000-0000-0000-0000-00000000000b', '22222222000122');

-- gravar_nota (como service_role)
set role service_role;
select pg_temp.ok(nf_gravar_nota('22222222000122', 'NFE', '{"chave":"K1","emit_cnpj":"999","emit_nome":"FORN","data_emissao":"2026-10-01T10:00:00-03:00","valor":10.5,"completo":false,"numero":"12"}', 1, 'p1') = 'nova', 'resumo novo');
select pg_temp.ok(nf_gravar_nota('22222222000122', 'NFE', '{"chave":"K1","emit_cnpj":"999","emit_nome":"FORN","valor":10.5,"completo":true,"numero":"12","dest_cnpj":"22222222000122"}', 2, 'p2') = 'atualizada', 'completo atualiza resumo');
select pg_temp.ok(nf_gravar_nota('22222222000122', 'NFE', '{"chave":"K1","emit_cnpj":"999","emit_nome":"FORN","completo":false}', 3, 'p3') = 'ignorada', 'resumo não sobrescreve completo');
select pg_temp.ok((select completo and xml_path = 'p2' and data_emissao is not null and valor = 10.50 from nf_notas where chave = 'K1'), 'campos preservados');
update nf_notas set situacao = 'Cancelada' where chave = 'K1';
select nf_gravar_nota('22222222000122', 'NFE', '{"chave":"K1","emit_cnpj":"999","emit_nome":"FORN","completo":true}', 4, null);
select pg_temp.ok((select situacao = 'Cancelada' and xml_path = 'p2' from nf_notas where chave = 'K1'), 'cancelada continua cancelada; xml_path mantido');
select pg_temp.ok(nf_gravar_nota('22222222000122', 'NFSE', '{"chave":"S1","emit_cnpj":"22222222000122","emit_nome":"LINUM","completo":true}', 9, 'p') = 'nova', 'NFS-e nova');
select pg_temp.ok((select papel from nf_notas where chave = 'S1') = 'emitida', 'papel emitida');
select nf_gravar_nota('11111111000111', 'NFE', '{"chave":"N1","emit_cnpj":"8","emit_nome":"X","completo":true}', 1, null);

-- vault
select nf_salvar_certificado('22222222000122', '{"cert_pem":"A","key_pem":"B"}', 'LINUM:22222222000122', '22222222000122', now() + interval '1 year');
select nf_salvar_certificado('22222222000122', '{"cert_pem":"A2","key_pem":"B2"}', 'LINUM:22222222000122', '22222222000122', now() + interval '1 year');
select pg_temp.ok(nf_ler_certificado('22222222000122') like '%A2%', 'service_role lê o certificado atualizado');
reset role;
select pg_temp.ok((select count(*) = 1 from vault.secrets), 'atualização reaproveita o mesmo segredo');
set role service_role;

-- travas
select pg_temp.ok(nf_travar_empresa('22222222000122'), 'trava livre');
select pg_temp.ok(not nf_travar_empresa('22222222000122'), 'segunda trava recusada');
select nf_liberar_empresa('22222222000122');
select pg_temp.ok(nf_travar_empresa('22222222000122'), 'trava após liberar');
reset role;

-- ---------------------------------------------------------------- RLS: cliente Linum
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 2 from nf_notas), 'cliente vê só as notas do CNPJ dele');
select pg_temp.ok((select bool_and(cnpj_consulta = '22222222000122') from nf_notas), 'nenhuma nota de outro CNPJ');
select pg_temp.ok((select count(*) = 1 from nf_empresas), 'cliente vê só a própria empresa');
do $$ begin
  begin perform nf_ler_certificado('22222222000122'); raise exception 'FALHOU: cliente leu certificado';
  exception when insufficient_privilege then raise notice 'ok  cliente não lê certificado'; end;
  begin perform nf_gravar_nota('22222222000122','NFE','{"chave":"Z"}',1,null); raise exception 'FALHOU: cliente gravou nota';
  exception when insufficient_privilege then raise notice 'ok  cliente não grava nota'; end;
  begin insert into nf_empresas (cnpj, nome) values ('33333333000133', 'Hack'); raise exception 'FALHOU: cliente criou empresa';
  exception when insufficient_privilege then raise notice 'ok  cliente não cria empresa'; end;
  begin insert into nf_acessos values ('00000000-0000-0000-0000-00000000000b', '11111111000111'); raise exception 'FALHOU: cliente se deu acesso';
  exception when insufficient_privilege then raise notice 'ok  cliente não se dá acesso'; end;
  begin update perfis set admin = true where user_id = auth.uid();
    if (select admin from perfis where user_id = auth.uid()) then raise exception 'FALHOU: cliente virou admin'; end if;
    raise notice 'ok  cliente não vira admin';
  end;
end $$;
-- cliente sem acesso
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from nf_notas) and (select count(*) = 0 from nf_empresas), 'usuário sem acesso não vê nada');
-- storage
reset role;
insert into storage.objects (bucket_id, name) values ('nf-xml', '22222222000122/nfe/K1.xml'), ('nf-xml', '11111111000111/nfe/N1.xml');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 1 from storage.objects), 'cliente só baixa XML do próprio CNPJ');
do $$ begin
  update nf_empresas set termo_status = 'dispensado' where cnpj = '22222222000122';
  if (select termo_status from nf_empresas where cnpj = '22222222000122') = 'dispensado' then raise exception 'FALHOU: cliente mexeu no termo'; end if;
  raise notice 'ok  cliente não altera o termo';
exception when insufficient_privilege then raise notice 'ok  cliente não altera o termo';
end $$;

-- ---------------------------------------------------------------- RLS: admin
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.ok((select count(*) = 3 from nf_notas) and (select count(*) = 2 from storage.objects), 'admin vê tudo');
insert into nf_empresas (cnpj, nome) values ('33333333000133', 'iGuardei');
update nf_empresas set nome = 'Linum Ipanema' where cnpj = '22222222000122';
select pg_temp.ok((select termo_status = 'pendente' from nf_empresas where cnpj = '33333333000133'), 'empresa nova nasce com termo pendente');
update nf_empresas set termo_status = 'assinado', termo_assinado_em = '2026-10-14', termo_signatario = 'Sócia' where cnpj = '33333333000133';
select pg_temp.ok((select termo_status = 'assinado' from nf_empresas where cnpj = '33333333000133'), 'admin registra o termo');
do $$ begin
  begin update nf_empresas set termo_status = 'qualquer' where cnpj = '33333333000133'; raise exception 'FALHOU: situação inválida aceita';
  exception when check_violation then raise notice 'ok  situação do termo só aceita pendente/assinado/dispensado'; end;
end $$;
do $$ begin
  begin update nf_empresas set ult_nsu_nfe = 999 where cnpj = '22222222000122'; raise exception 'FALHOU: admin mexeu no NSU pela tela';
  exception when insufficient_privilege then raise notice 'ok  NSU protegido até do admin (só as funções mexem)'; end;
end $$;
-- NF-e liga/desliga e trava 656
select pg_temp.ok((select nfe_ativa from nf_empresas where cnpj = '22222222000122'), 'NF-e nasce ligada');
reset role;
update nf_empresas set nfe_ativa = false, nfe_656_seguidas = 2, nfe_pausa_motivo = 'Pausada: 656' where cnpj = '22222222000122';
select pg_temp.ok((select nfe_pausa_motivo = 'Pausada: 656' from nf_empresas where cnpj = '22222222000122'), 'trava grava o motivo');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
update nf_empresas set nfe_ativa = true where cnpj = '22222222000122';
select pg_temp.ok((select nfe_ativa and nfe_656_seguidas = 0 and nfe_pausa_motivo is null from nf_empresas where cnpj = '22222222000122'),
  'admin religa a NF-e e a contagem/motivo zeram');
update nf_empresas set nfe_ativa = false where cnpj = '22222222000122';
select pg_temp.ok((select not nfe_ativa and nfe_pausa_motivo is null from nf_empresas where cnpj = '22222222000122'), 'admin desliga a NF-e à mão');
update nf_empresas set nfe_ativa = true where cnpj = '22222222000122';
do $$ begin
  begin update nf_empresas set nfe_656_seguidas = 0 where cnpj = '22222222000122'; raise exception 'FALHOU: admin mexeu na contagem 656';
  exception when insufficient_privilege then raise notice 'ok  contagem 656 só pelas funções'; end;
end $$;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
do $$ begin
  update nf_empresas set nfe_ativa = false where cnpj = '22222222000122';
  if not (select nfe_ativa from nf_empresas where cnpj = '22222222000122') then raise exception 'FALHOU: cliente desligou a NF-e'; end if;
  raise notice 'ok  cliente não liga/desliga a NF-e';
exception when insufficient_privilege then raise notice 'ok  cliente não liga/desliga a NF-e';
end $$;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
insert into nf_acessos values ('00000000-0000-0000-0000-00000000000c', '33333333000133');
select pg_temp.ok((select count(*) = 3 from nf_empresas), 'admin cadastra empresa e libera acesso');
reset role;

-- ---------------------------------------------------------------- Área do Cliente: apps
insert into apps (id, nome, url, ativo) values ('chamados', 'Chamados', '/apps/chamados/', true), ('velho', 'Velho', '/v/', false);
insert into app_acessos values ('00000000-0000-0000-0000-00000000000b', 'notas'), ('00000000-0000-0000-0000-00000000000b', 'velho');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select array_agg(id order by id) = array['notas'] from apps), 'cliente vê só app liberado e ativo');
do $$ begin
  begin insert into app_acessos values ('00000000-0000-0000-0000-00000000000b', 'chamados'); raise exception 'FALHOU: cliente se liberou app';
  exception when insufficient_privilege then raise notice 'ok  cliente não se libera app'; end;
  begin insert into apps (id, nome, url) values ('hack', 'Hack', '/h/'); raise exception 'FALHOU: cliente criou app';
  exception when insufficient_privilege then raise notice 'ok  cliente não cria app'; end;
end $$;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from apps), 'login sem app liberado não vê apps');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.ok((select count(*) = 19 from apps), 'admin vê todos os apps, inclusive inativos');
insert into app_acessos values ('00000000-0000-0000-0000-00000000000c', 'chamados');
update apps set ativo = false where id = 'chamados';
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from apps), 'app desativado some para o cliente');
reset role;
select pg_temp.ok((select cartao_url = '/apps/notas/ajuda/cartao.html' and manual_url = '/apps/notas/ajuda/manual.html' from apps where id = 'notas'),
  'app Notas tem cartão de referência e manual');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select manual_url <> '' from apps where id = 'notas'), 'cliente lê o endereço do manual');
reset role;
-- ---------------------------------------------------------------- auditoria
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
insert into nf_acessos values ('00000000-0000-0000-0000-00000000000c', '22222222000122');
delete from nf_acessos where user_id = '00000000-0000-0000-0000-00000000000c' and cnpj = '22222222000122';
update nf_empresas set termo_status = 'assinado', termo_signatario = 'Sócia Linum', termo_assinado_em = '2026-10-14' where cnpj = '22222222000122';
select pg_temp.ok((select count(*) = 2 from auditoria where acao in ('acesso_empresa_liberado', 'acesso_empresa_retirado')
  and cnpj = '22222222000122' and papel = 'admin' and email = 'marco@nervia.com.br' and detalhes->>'login' = 'outro@x.com'), 'auditoria registra quem liberou/retirou acesso');
select pg_temp.ok((select count(*) >= 1 from auditoria where acao = 'termo_registrado' and detalhes->>'signatario' = 'Sócia Linum'), 'auditoria registra o termo');
select pg_temp.ok((select count(*) >= 1 from auditoria where acao in ('nfe_ligada', 'nfe_desligada') and papel = 'admin'), 'auditoria registra NF-e ligada/desligada');
do $$ begin
  begin insert into auditoria (papel, acao) values ('admin', 'forjado'); raise exception 'FALHOU: tela gravou auditoria';
  exception when insufficient_privilege then raise notice 'ok  tela não grava auditoria direto'; end;
  begin update auditoria set acao = 'x'; raise exception 'FALHOU: admin alterou auditoria';
  exception when insufficient_privilege or raise_exception then raise notice 'ok  admin não altera auditoria'; end;
end $$;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) > 0 and bool_and(cnpj = '22222222000122') from auditoria), 'cliente vê só a auditoria da própria empresa');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from auditoria where cnpj is distinct from '33333333000133'), 'login só vê auditoria das empresas que acessa (nem a geral)');
reset role;
set role service_role;
insert into auditoria (user_id, email, papel, acao, cnpj, detalhes, ip, navegador)
values ('00000000-0000-0000-0000-00000000000b', 'financeiro@linum.com.br', 'cliente', 'manifestacao_ciencia', '22222222000122', '{"protocolos":["135"]}', '1.2.3.4', 'teste');
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'manifestacao_ciencia'), 'funções gravam auditoria');
do $$ begin
  begin delete from auditoria; raise exception 'FALHOU: apagou auditoria';
  exception when raise_exception then raise notice 'ok  auditoria não pode ser apagada nem pelas funções'; end;
end $$;
reset role;
do $$ begin
  begin update auditoria set acao = 'x'; raise exception 'FALHOU: superusuário alterou';
  exception when raise_exception then raise notice 'ok  auditoria imutável até para o dono do banco (gatilho)'; end;
end $$;
-- ---------------------------------------------------------------- acessos do site
do $$ declare seg text := (select valor from site_config where chave = 'acessos_segredo'); begin
  if length(seg) < 40 then raise exception 'FALHOU: segredo gerado na migração'; end if;
  raise notice 'ok  migração gera o segredo do worker';
end $$;
set role anon;
do $$ begin
  begin perform site_registrar_acesso('errado', '1.1.1.1', 'BR', 'Rio de Janeiro', 'RJ', 'Niterói', '/', '', 'Mozilla');
    raise exception 'FALHOU: aceitou segredo errado';
  exception when insufficient_privilege then raise notice 'ok  segredo errado é recusado'; end;
  begin perform 1 from site_config; raise exception 'FALHOU: anon leu o segredo';
  exception when insufficient_privilege then raise notice 'ok  anon não lê o segredo'; end;
  begin insert into site_acessos (ip) values ('9.9.9.9'); raise exception 'FALHOU: anon gravou direto';
  exception when insufficient_privilege then raise notice 'ok  anon não grava direto em site_acessos'; end;
end $$;
reset role;
create temp table seg as select valor from site_config where chave = 'acessos_segredo';
grant select on seg to anon;
set role anon;
select site_registrar_acesso((select valor from seg), '1.1.1.1', 'BR', 'Rio de Janeiro', 'RJ', 'Niterói', '/', 'google.com', 'Mozilla/5.0 (iPhone)');
select site_registrar_acesso((select valor from seg), '1.1.1.1', 'BR', 'Rio de Janeiro', 'RJ', 'Niterói', '/', '', 'Mozilla/5.0 (iPhone)');
select site_registrar_acesso((select valor from seg), '1.1.1.1', 'BR', 'Rio de Janeiro', 'RJ', 'Niterói', '/demo/', '', 'Mozilla/5.0 (iPhone)');
select site_registrar_acesso((select valor from seg), '2.2.2.2', 'BR', 'São Paulo', 'SP', 'Campinas', '/', '', 'Googlebot/2.1');
reset role;
select pg_temp.ok((select count(*) = 2 from site_acessos), 'grava acessos; recarga em 10 s e robô não contam');
select pg_temp.ok((select dispositivo = 'Celular' and origem = 'google.com' and estado_sigla = 'RJ' from site_acessos where pagina = '/'), 'grava local, origem e aparelho');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 0 from site_acessos), 'cliente não vê acessos do site');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.ok((select count(*) = 2 from site_acessos), 'admin vê acessos do site');
reset role;
update site_acessos set quando = now() - interval '91 days' where pagina = '/demo/';
select pg_temp.ok(site_anonimizar_acessos() = 1, 'anonimiza depois de 90 dias');
select pg_temp.ok((select ip is null and navegador is null and cidade = 'Niterói' from site_acessos where pagina = '/demo/')
  and (select ip = '1.1.1.1' from site_acessos where pagina = '/'), 'some IP e navegador; contagem e local ficam');
-- ---------------------------------------------------------------- Auditoria de Telefonia Móvel (tel_)
reset role;
reset request.jwt.claim.sub;
select pg_temp.ok((select count(*) = 1 from apps where id = 'telefonia' and cartao_url like '/apps/telefonia/ajuda/%'), 'app telefonia cadastrado com cartão e manual');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
insert into tel_relatorios (id, titulo, empresa, linhas, dados) values
  ('10000000-0000-0000-0000-000000000001', 'Cliente A', 'CLIENTE A LTDA', '[{"n":"5521900000001","dono":"Ana","fr":100}]', '{"inicio":"2026-04-01","fim":"2026-10-15"}'),
  ('10000000-0000-0000-0000-000000000002', 'Cliente B', 'CLIENTE B LTDA', '[]', '{"inicio":"2026-05-01","fim":"2026-10-15"}');
insert into tel_acessos values ('00000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-000000000001');
select pg_temp.ok((select count(*) = 2 from tel_relatorios), 'admin vê todos os relatórios (publicados ou não)');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 0 from tel_relatorios), 'cliente não vê relatório ainda não publicado');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
update tel_relatorios set publicado = true;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 1 and min(titulo) = 'Cliente A' from tel_relatorios), 'cliente vê só o relatório publicado e liberado para ele');
update tel_relatorios set titulo = 'hack';
select pg_temp.ok((select titulo from tel_relatorios) = 'Cliente A', 'cliente não altera relatório');
do $$ begin
  begin insert into tel_relatorios (titulo) values ('x'); raise exception 'FALHOU: cliente criou relatório';
  exception when insufficient_privilege then raise notice 'ok  cliente não cria relatório'; end;
  begin insert into tel_acessos values ('00000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-000000000002'); raise exception 'FALHOU: cliente se liberou';
  exception when insufficient_privilege then raise notice 'ok  cliente não libera acesso para si'; end;
end $$;
delete from tel_relatorios;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from tel_relatorios), 'login sem acesso não vê relatório publicado');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.ok((select count(*) = 2 from tel_relatorios), 'exclusão do cliente não teve efeito');
update tel_relatorios set dados = '{"inicio":"2026-04-01","fim":"2026-11-15"}' where titulo = 'Cliente A';
select pg_temp.ok((select dados_em is not null and atualizado_em is not null from tel_relatorios where titulo = 'Cliente A'), 'carimbo de dados pelo servidor');
insert into tel_arquivos (relatorio_id, nome, tipo, conteudo) values ('10000000-0000-0000-0000-000000000001', 'Relatorio-Dados-1.csv', 'dados', 'x');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 0 from tel_arquivos), 'cliente não lê os arquivos originais');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
delete from tel_acessos;
delete from tel_relatorios where titulo = 'Cliente B';
reset role;
select pg_temp.ok((select count(*) from auditoria where acao like 'telefonia_%') = 9
  and exists (select 1 from auditoria where acao = 'telefonia_dados_atualizados' and detalhes ->> 'periodo' = '2026-04-01 a 2026-11-15' and papel = 'admin')
  and exists (select 1 from auditoria where acao = 'telefonia_acesso_liberado' and detalhes ->> 'login' = 'financeiro@linum.com.br'),
  'auditoria: criar (2), liberar, publicar (2), dados, arquivo, retirar acesso, excluir');

-- ---------------------------------------------------------------- Orçamentos de Compras (cmp_)
reset role;
reset request.jwt.claim.sub;
create or replace function pg_temp.erro(cmd text, trecho text, nome text) returns void language plpgsql as $$
begin
  begin execute cmd; exception when others then
    if sqlerrm ilike '%' || trecho || '%' then raise notice 'ok  %', nome; return; end if;
    raise exception 'FALHOU: % (erro diferente: %)', nome, sqlerrm;
  end;
  raise exception 'FALHOU: % (não deu erro)', nome;
end $$;
create or replace function pg_temp.como(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;
select pg_temp.ok((select count(*) = 22 and bool_and(descricao <> '') from cmp_grupos) and not exists (select 1 from cmp_grupos where nome in ('Tecnologia', 'Refrigeração', 'Jardinagem'))
  and (select string_agg(nome, '|' order by ordem) from (select nome, ordem from cmp_grupos order by ordem limit 3) x) = 'Informática e tecnologia|Papelaria e material de escritório|Material de limpeza e higiene',
  'grupos de compra da lista do Marco, com descrição e na ordem');
select pg_temp.ok((select count(*) = 1 from apps where id = 'compras' and cartao_url = '/apps/compras/ajuda/cartao.html' and mapa_url = '/apps/compras/ajuda/mapa.html'), 'app compras cadastrado com cartão, manual e mapa mental');
select pg_temp.ok(cmp_doc_valido('PJ', '11222333000181') and cmp_doc_valido('PJ', '12ABC345000188') and cmp_doc_valido('PF', '52998224725')
  and not cmp_doc_valido('PJ', '11222333000182') and not cmp_doc_valido('PF', '11111111111') and not cmp_doc_valido('PJ', '12ABC345000189'),
  'CPF, CNPJ numérico e CNPJ alfanumérico: dígitos verificadores');
insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000000d1', 'solicitante@itaipu.com', '{"nome":"Carla"}'),
  ('00000000-0000-0000-0000-0000000000d2', 'comprador@itaipu.com', '{"nome":"Rafael"}'),
  ('00000000-0000-0000-0000-0000000000d3', 'gerente@itaipu.com', '{"nome":"Sonia"}'),
  ('00000000-0000-0000-0000-0000000000d4', 'diretor@adm.com', '{"nome":"Augusto"}'),
  ('00000000-0000-0000-0000-0000000000d5', 'comprador@parksul.com', '{"nome":"Paulo"}');
insert into cmp_unidades (id, nome) values ('20000000-0000-0000-0000-000000000002', 'Filial Park Sul');
insert into cmp_membros select '00000000-0000-0000-0000-0000000000d1', id, 'solicitante' from cmp_unidades where nome = 'Multicenter Itaipu';
insert into cmp_membros select '00000000-0000-0000-0000-0000000000d2', id, 'comprador' from cmp_unidades where nome = 'Multicenter Itaipu';
insert into cmp_membros select '00000000-0000-0000-0000-0000000000d3', id, 'gerente' from cmp_unidades where nome = 'Multicenter Itaipu';
insert into cmp_membros select '00000000-0000-0000-0000-0000000000d4', id, 'diretor' from cmp_unidades where nome = 'Multicenter Itaipu';
insert into cmp_membros values ('00000000-0000-0000-0000-0000000000d5', '20000000-0000-0000-0000-000000000002', 'comprador');
create temp table ids (k text primary key, v text);
insert into ids select 'itaipu', id::text from cmp_unidades where nome = 'Multicenter Itaipu';
grant all on ids to authenticated;
create or replace function pg_temp.id(k text) returns text language sql as $$ select v from ids where ids.k = id.k $$;

set role authenticated;
-- solicitante cria requisição; status/autor vêm do servidor
select pg_temp.como('00000000-0000-0000-0000-0000000000d1');
insert into cmp_requisicoes (unidade_id, grupo, titulo, quantidade, valor_estimado) values (pg_temp.id('itaipu')::uuid, 'Informática e tecnologia', 'Switch 24 portas', 2, 9000);
select pg_temp.ok((select status = 'nova' and solicitante_nome = 'Carla' and id = 1001 from cmp_requisicoes), 'solicitante cria requisição (nº 1001, nova, autor do servidor)');
select pg_temp.erro($$insert into cmp_requisicoes (unidade_id, grupo, titulo, status) values ('$$ || pg_temp.id('itaipu') || $$', 'Informática e tecnologia', 'x', 'aprovada')$$, 'permission', 'tela não escolhe status da requisição');
select pg_temp.erro($$select cmp_salvar_fornecedor(null, 'PJ', '11.222.333/0001-81', 'Forn A', '{"Informática e tecnologia"}', '', '', '', null, '', '$$ || pg_temp.id('itaipu') || $$')$$, 'comprador, gerente ou diretor', 'solicitante não cadastra fornecedor');
-- outra unidade não vê
select pg_temp.como('00000000-0000-0000-0000-0000000000d5');
select pg_temp.ok((select count(*) = 0 from cmp_requisicoes), 'comprador do Park Sul não vê requisições do Itaipu');
select pg_temp.erro($$insert into cmp_requisicoes (unidade_id, grupo, titulo) values ('$$ || pg_temp.id('itaipu') || $$', 'Informática e tecnologia', 'x')$$, 'row-level security', 'não cria requisição em unidade alheia');
-- login sem papel nenhum não vê fornecedores
select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.ok((select count(*) = 0 from cmp_fornecedores_lista()), 'login sem papel em Compras não vê fornecedores');
select pg_temp.erro('select * from cmp_fornecedores', 'permission', 'tabela de fornecedores (com CPF) não é lida direto');

-- comprador cadastra fornecedores
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
insert into ids select 'fa', cmp_salvar_fornecedor(null, 'PJ', '11.222.333/0001-81', 'Forn A', '{"Informática e tecnologia"}', 'Ana', '', '', current_date + 100, '', pg_temp.id('itaipu')::uuid);
insert into ids select 'fb', cmp_salvar_fornecedor(null, 'PJ', '22333444000181', 'Forn B', '{"Informática e tecnologia"}', '', '', '', current_date + 100, '', pg_temp.id('itaipu')::uuid);
insert into ids select 'fc', cmp_salvar_fornecedor(null, 'PJ', '12abc345000188', 'Forn C (alfanumérico)', '{"Informática e tecnologia"}', '', '', '', current_date + 100, '', pg_temp.id('itaipu')::uuid);
insert into ids select 'fp', cmp_salvar_fornecedor(null, 'PF', '529.982.247-25', 'José Eletricista', '{"Água e energia"}', '', '', '', current_date + 100, '', pg_temp.id('itaipu')::uuid);
insert into ids select 'fv', cmp_salvar_fornecedor(null, 'PJ', '33444555000181', 'Forn Vencido', '{"Informática e tecnologia"}', '', '', '', current_date - 1, '', pg_temp.id('itaipu')::uuid);
select pg_temp.erro($$select cmp_salvar_fornecedor(null, 'PJ', '11222333000181', 'Duplicado', '{}', '', '', '', null, '', '$$ || pg_temp.id('itaipu') || $$')$$, 'já está cadastrado: Forn A', 'CNPJ duplicado é recusado e mostra o existente');
select pg_temp.erro($$select cmp_salvar_fornecedor(null, 'PF', '52998224726', 'Errado', '{}', '', '', '', null, '', '$$ || pg_temp.id('itaipu') || $$')$$, 'CPF inválido', 'CPF com dígito errado é recusado');
select pg_temp.ok((select documento = '12ABC345000188' from cmp_fornecedores_lista() where nome like 'Forn C%'), 'CNPJ alfanumérico gravado normalizado (maiúsculas, sem pontuação)');
select pg_temp.ok((select documento = '52998224725' and cadastrado_nome = 'Rafael' from cmp_fornecedores_lista() where tipo = 'PF'), 'quem cadastrou vê o CPF completo e fica registrado');
select pg_temp.como('00000000-0000-0000-0000-0000000000d1');
select pg_temp.ok((select documento = '***982247**' from cmp_fornecedores_lista() where tipo = 'PF'), 'outros veem o CPF mascarado');
select pg_temp.erro($$select cmp_salvar_fornecedor('$$ || pg_temp.id('fa') || $$', 'PJ', '', 'Hack', '{}', '', '', '', null, '', null)$$, 'Só quem cadastrou', 'só quem cadastrou altera o fornecedor');
select pg_temp.como('00000000-0000-0000-0000-0000000000d5');
select pg_temp.ok((select count(*) = 5 from cmp_fornecedores_lista()), 'base de fornecedores é única (Park Sul vê os do Itaipu)');

-- cotação
select pg_temp.como('00000000-0000-0000-0000-0000000000d1');
select pg_temp.erro('select cmp_salvar_proposta(1001, ''' || pg_temp.id('fa') || ''', 4000, 100, 0, 10, ''30 dias'', 30, null, '''')', 'precisa ser: comprador', 'solicitante não registra proposta');
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select pg_temp.erro('select cmp_salvar_proposta(1001, ''' || pg_temp.id('fv') || ''', 1, 0, 0, 1, ''x'', 0, null, '''')', 'certidões de Forn Vencido venceram', 'fornecedor com certidão vencida não entra');
select cmp_salvar_proposta(1001, pg_temp.id('fa')::uuid, 4000, 100, 0, 10, '30 dias', 30, null, '');
select cmp_salvar_proposta(1001, pg_temp.id('fb')::uuid, 4300, 0, 0, 3, 'À vista', 0, null, '');
select pg_temp.ok((select status = 'cotacao' from cmp_requisicoes where id = 1001), 'primeira proposta passa a requisição para Em cotação');
select pg_temp.ok((select id::text from cmp_propostas where fornecedor_id = pg_temp.id('fa')::uuid) is not null, 'membro lê as propostas');
insert into ids select 'pa', id::text from cmp_propostas where fornecedor_id = pg_temp.id('fa')::uuid;
insert into ids select 'pb', id::text from cmp_propostas where fornecedor_id = pg_temp.id('fb')::uuid;
select pg_temp.erro('select cmp_escolher(1001, ' || pg_temp.id('pb') || ', '''')', 'não é o menor preço', 'escolher quem não é o menor preço exige justificativa');
select cmp_escolher(1001, pg_temp.id('pb')::bigint, 'Prazo de 3 dias; o outro leva 10.');
select pg_temp.erro('select cmp_enviar_aprovacao(1001)', 'mínimo é 3', 'trava: menos de 3 propostas não vai para aprovação');
select cmp_salvar_proposta(1001, pg_temp.id('fc')::uuid, 4500, 0, 0, 5, '28 dias', 28, null, '');
select pg_temp.ok((select proposta_escolhida is null from cmp_requisicoes where id = 1001), 'mudança nas propostas desfaz a escolha');
-- re-cotação: Forn A baixa o preço
select cmp_salvar_proposta(1001, pg_temp.id('fa')::uuid, 3900, 100, 0, 10, '30 dias', 30, null, '');
select pg_temp.ok((select rodada = 2 and preco_anterior = 4000 from cmp_propostas where id = pg_temp.id('pa')::bigint), 're-cotação guarda o preço anterior e a rodada');
select cmp_escolher(1001, pg_temp.id('pb')::bigint, 'Prazo de 3 dias; o outro leva 10.');
select pg_temp.ok(cmp_enviar_aprovacao(1001) = 'gerente', '8.600 (não é o menor) vai ao Gerente');
select pg_temp.ok((select fornecedor_novo and cadastrado_pelo_comprador and status = 'aprovacao' from cmp_requisicoes where id = 1001), 'marca fornecedor novo e cadastrado pelo próprio comprador');
select pg_temp.erro('select cmp_decidir(1001, true, '''', false)', 'Esta etapa é do Gerente', 'comprador não aprova');
select pg_temp.como('00000000-0000-0000-0000-0000000000d4');
select pg_temp.erro('select cmp_decidir(1001, true, '''', false)', 'Esta etapa é do Gerente', 'Diretor não pula a etapa do Gerente');
select pg_temp.como('00000000-0000-0000-0000-0000000000d3');
select pg_temp.erro('select cmp_decidir(1001, false, '''', false)', 'motivo', 'reprovar exige motivo');
select pg_temp.ok(cmp_decidir(1001, true, 'ok', true) = 'aprovada', 'Gerente aprova (até 50 mil termina aqui)');
select pg_temp.ok((select count(*) = 1 from cmp_avais where fornecedor_id = pg_temp.id('fb')::uuid), 'Gerente deu o aval ao aprovar');
select pg_temp.erro('insert into cmp_aprovacoes (requisicao_id, etapa, decisao) values (1001, ''diretor'', ''aprovado'')', 'permission', 'aprovação não é gravada direto pela tela');
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select cmp_emitir_pedido(1001);
select cmp_marcar_entregue(1001);
select pg_temp.erro('select cmp_avaliar(1001, 5, 5, 5, 5, '''')', 'precisa ser: gerente', 'só o Gerente avalia');
select pg_temp.como('00000000-0000-0000-0000-0000000000d3');
select cmp_avaliar(1001, 5, 4, 5, 4, 'Entregou antes do prazo');
select pg_temp.ok((select nota = 4.5 and avaliacoes = 1 and compras = 1 from cmp_fornecedores_lista() where nome = 'Forn B'), 'nota = média da avaliação; compra contada');
select pg_temp.ok((select status = 'concluida' from cmp_requisicoes where id = 1001), 'avaliação conclui a requisição');

-- segunda compra com Forn B, barata e menor preço: agora é automática (não é mais fornecedor novo)
select pg_temp.como('00000000-0000-0000-0000-0000000000d1');
insert into cmp_requisicoes (unidade_id, grupo, titulo, quantidade) values (pg_temp.id('itaipu')::uuid, 'Informática e tecnologia', 'Cabo de rede', 1);
insert into ids select 'r2', max(id)::text from cmp_requisicoes;
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select cmp_salvar_proposta(pg_temp.id('r2')::bigint, pg_temp.id('fb')::uuid, 300, 0, 0, 2, 'À vista', 0, null, '');
select cmp_salvar_proposta(pg_temp.id('r2')::bigint, pg_temp.id('fa')::uuid, 350, 0, 0, 2, 'À vista', 0, null, '');
select cmp_salvar_proposta(pg_temp.id('r2')::bigint, pg_temp.id('fc')::uuid, 360, 0, 0, 2, 'À vista', 0, null, '');
select cmp_escolher(pg_temp.id('r2')::bigint, (select id from cmp_propostas where requisicao_id = pg_temp.id('r2')::bigint and fornecedor_id = pg_temp.id('fb')::uuid), '');
select pg_temp.ok(cmp_enviar_aprovacao(pg_temp.id('r2')::bigint) = 'automatica', 'até 5 mil, menor preço e fornecedor já usado: aprovação automática');
select pg_temp.ok((select count(*) = 1 from cmp_aprovacoes where requisicao_id = pg_temp.id('r2')::bigint and etapa = 'sistema'), 'aprovação automática registrada');

-- terceira: barata e menor preço, mas fornecedor NOVO → Gerente; acima de 50 mil → Diretor
select pg_temp.como('00000000-0000-0000-0000-0000000000d1');
insert into cmp_requisicoes (unidade_id, grupo, titulo, quantidade) values (pg_temp.id('itaipu')::uuid, 'Informática e tecnologia', 'Servidor', 1);
insert into ids select 'r3', max(id)::text from cmp_requisicoes;
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select cmp_salvar_proposta(pg_temp.id('r3')::bigint, pg_temp.id('fc')::uuid, 60000, 0, 0, 20, '30/60', 45, null, '');
select cmp_excecao(pg_temp.id('r3')::bigint, 'Revenda exclusiva do fabricante no estado.');
select cmp_escolher(pg_temp.id('r3')::bigint, (select id from cmp_propostas where requisicao_id = pg_temp.id('r3')::bigint), '');
select pg_temp.ok(cmp_enviar_aprovacao(pg_temp.id('r3')::bigint) = 'diretor', 'exceção de exclusividade libera envio com 1 proposta; acima de 50 mil = Diretor');
select pg_temp.como('00000000-0000-0000-0000-0000000000d3');
select pg_temp.ok(cmp_decidir(pg_temp.id('r3')::bigint, true, '', false) = 'aprovacao', 'Gerente aprova e segue para o Diretor');
select pg_temp.ok((select count(*) = 0 from cmp_avais where fornecedor_id = pg_temp.id('fc')::uuid), 'sem marcar, não dá aval');
select pg_temp.como('00000000-0000-0000-0000-0000000000d4');
select pg_temp.ok(cmp_decidir(pg_temp.id('r3')::bigint, true, 'ok diretoria', false) = 'aprovada', 'Diretor aprova');

-- quem envia não aprova (mesmo tendo papel de gerente)
reset role;
insert into cmp_membros select '00000000-0000-0000-0000-0000000000d2', pg_temp.id('itaipu')::uuid, 'gerente';
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000000d1');
insert into cmp_requisicoes (unidade_id, grupo, titulo, quantidade) values (pg_temp.id('itaipu')::uuid, 'Informática e tecnologia', 'Mouse', 1);
insert into ids select 'r4', max(id)::text from cmp_requisicoes;
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select cmp_salvar_proposta(pg_temp.id('r4')::bigint, pg_temp.id('fa')::uuid, 100, 0, 0, 2, 'À vista', 0, null, '');
select cmp_excecao(pg_temp.id('r4')::bigint, 'Teste de segregação de funções.');
select cmp_escolher(pg_temp.id('r4')::bigint, (select id from cmp_propostas where requisicao_id = pg_temp.id('r4')::bigint), '');
select pg_temp.ok(cmp_enviar_aprovacao(pg_temp.id('r4')::bigint) = 'gerente', 'fornecedor novo (Forn A nunca comprado) vai ao Gerente mesmo barato');
select pg_temp.erro('select cmp_decidir(' || pg_temp.id('r4') || ', true, '''', false)', 'não pode aprová-la', 'quem enviou não aprova a própria compra');
select pg_temp.como('00000000-0000-0000-0000-0000000000d3');
select cmp_decidir(pg_temp.id('r4')::bigint, false, 'Comprar no almoxarifado.', false);
select pg_temp.ok((select status = 'reprovada' from cmp_requisicoes where id = pg_temp.id('r4')::bigint), 'Gerente reprova com motivo');

-- aval por unidade: Gerente do Itaipu não dá aval pelo Park Sul
select pg_temp.erro('select cmp_aval(''' || pg_temp.id('fa') || ''', ''20000000-0000-0000-0000-000000000002'', true)', 'Só o Gerente', 'aval é por unidade');
select cmp_aval(pg_temp.id('fa')::uuid, pg_temp.id('itaipu')::uuid, true);
select pg_temp.ok((select jsonb_array_length(avais) = 1 and avais->0->>'unidade' = 'Multicenter Itaipu' from cmp_fornecedores_lista() where nome = 'Forn A'), 'aval do Itaipu aparece na lista');

-- imutabilidade e auditoria
reset role;
select pg_temp.erro('delete from cmp_historico', 'somente inclusão', 'histórico não pode ser apagado (nem pelo dono)');
select pg_temp.erro('update cmp_avaliacoes set prazo = 1', 'somente inclusão', 'avaliação não pode ser alterada');
select pg_temp.ok((select count(*) >= 25 from cmp_historico) and exists (select 1 from auditoria where acao = 'compras_aprovada_gerente')
  and exists (select 1 from auditoria where acao = 'compras_fornecedor_avaliado') and exists (select 1 from auditoria where acao = 'compras_papel_concedido'),
  'histórico do app e auditoria da plataforma gravados');
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000000d5');
select pg_temp.ok((select count(*) = 0 from cmp_historico where unidade_id = pg_temp.id('itaipu')::uuid), 'histórico do Itaipu não aparece para o Park Sul');
reset role;
-- ---------------------------------------------------------------- Compras fase 2: proposta enviada pelo fornecedor (link)
grant all on ids to anon;
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000000d1');
insert into cmp_requisicoes (unidade_id, grupo, titulo, quantidade, valor_estimado, descricao) values (pg_temp.id('itaipu')::uuid, 'Informática e tecnologia', 'Nobreak 3 kVA', 2, 7000, 'Senoidal, rack');
insert into ids select 'r5', max(id)::text from cmp_requisicoes;
select pg_temp.erro('select cmp_convidar(' || pg_temp.id('r5') || ', ''' || pg_temp.id('fa') || ''', '''', '''', '''', current_date + 5)', 'precisa ser: comprador', 'solicitante não convida fornecedor');
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select pg_temp.erro('select cmp_convidar(' || pg_temp.id('r5') || ', ''' || pg_temp.id('fa') || ''', '''', '''', '''', cmp_hoje() - 1)', 'hoje ou depois', 'prazo no passado é recusado');
insert into ids select 'ca', cmp_convidar(pg_temp.id('r5')::bigint, pg_temp.id('fa')::uuid, '', '21999990000', '', current_date + 5) ->> 'codigo';
select pg_temp.ok(pg_temp.id('ca') ~ '^[0-9a-f]{64}$', 'convite gera código de 64 caracteres');
select pg_temp.ok((select status = 'cotacao' from cmp_requisicoes where id = pg_temp.id('r5')::bigint), 'convidar passa a requisição para Em cotação');
select pg_temp.erro('select cmp_convidar(' || pg_temp.id('r5') || ', ''' || pg_temp.id('fa') || ''', '''', '''', '''', current_date + 5)', 'já tem convite', 'um convite ativo por fornecedor na requisição');
select pg_temp.erro('select cmp_convidar(' || pg_temp.id('r5') || ', null, '''', '''', '''', current_date + 5)', 'sem cadastro', 'convite sem cadastro exige o nome do contato');
insert into ids select 'cn', cmp_convidar(pg_temp.id('r5')::bigint, null, 'Energia Total (Marcos)', '', 'marcos@energiatotal.com', current_date + 5) ->> 'codigo';
insert into ids select 'cx', cmp_convidar(pg_temp.id('r5')::bigint, null, 'Contato que tenta usar CNPJ alheio', '', '', current_date + 5) ->> 'codigo';
select pg_temp.como('00000000-0000-0000-0000-0000000000d5');
select pg_temp.ok((select count(*) = 0 from cmp_convites), 'Park Sul não vê convites do Itaipu');

-- fornecedor, sem login
reset request.jwt.claim.sub;
set role anon;
set request.headers = '{"x-forwarded-for":"200.10.20.30, 10.0.0.1","user-agent":"NavegadorTeste/1.0"}';
select pg_temp.erro('select cmp_cotacao_ler(''abc'')', 'inválido', 'código malformado é recusado');
select pg_temp.erro('select cmp_cotacao_ler(''' || repeat('0', 64) || ''')', 'inválido', 'código inexistente é recusado');
select pg_temp.erro('select * from cmp_convites', 'permission', 'anônimo não lê convites');
select pg_temp.erro('select * from cmp_propostas', 'permission', 'anônimo não lê propostas');
select pg_temp.ok((select x->>'situacao' = 'aberto' and x->'requisicao'->>'titulo' = 'Nobreak 3 kVA' and x->'fornecedor'->>'nome' = 'Forn A'
  and not (x->'requisicao') ? 'valor_estimado' and x->'proposta' = 'null'::jsonb from cmp_cotacao_ler(pg_temp.id('ca')) x),
  'fornecedor lê a requisição pelo código (sem valor estimado)');
select pg_temp.erro($$select cmp_cotacao_enviar('$$ || pg_temp.id('ca') || $$', '{"preco_unitario":"3000","prazo_dias":"7","declarante":"Ana Souza"}')$$, 'declaração', 'sem marcar a declaração não envia');
select pg_temp.erro($$select cmp_cotacao_enviar('$$ || pg_temp.id('ca') || $$', '{"preco_unitario":"3000","prazo_dias":"7","aceite":true}')$$, 'seu nome', 'sem o nome de quem envia não envia');
select pg_temp.erro($$select cmp_cotacao_enviar('$$ || pg_temp.id('ca') || $$', '{"preco_unitario":"abc","prazo_dias":"7","declarante":"Ana","aceite":true}')$$, 'Confira os números', 'número inválido é recusado');
select pg_temp.erro($$select cmp_cotacao_enviar('$$ || pg_temp.id('ca') || $$', '{"preco_unitario":"3000","prazo_dias":"7","declarante":"Ana Souza","aceite":true,"anexo":"$$ || pg_temp.id('ca') || $$/nao-existe.pdf"}')$$, 'PDF não foi recebido', 'anexo que não está no Storage é recusado');
select pg_temp.erro($$insert into storage.objects (bucket_id, name) values ('cmp-propostas', '$$ || repeat('0', 64) || $$/x.pdf')$$, 'row-level security', 'Storage: PDF só entra na pasta de convite aberto');
insert into storage.objects (bucket_id, name) values ('cmp-propostas', pg_temp.id('ca') || '/1.pdf');
select pg_temp.ok((cmp_cotacao_enviar(pg_temp.id('ca'), jsonb_build_object('preco_unitario', '3000', 'frete', '50', 'prazo_dias', '7', 'pagamento', '30 dias',
  'pagamento_dias', '30', 'declarante', 'Ana Souza', 'aceite', true, 'anexo', pg_temp.id('ca') || '/1.pdf')) ->> 'protocolo') like 'P-%', 'fornecedor envia a proposta com PDF e recebe protocolo');
select pg_temp.ok((select x->'proposta'->>'preco_unitario' = '3000.00' and (x->'proposta'->>'tem_anexo')::boolean from cmp_cotacao_ler(pg_temp.id('ca')) x), 'fornecedor vê a própria proposta pelo link');
select cmp_cotacao_enviar(pg_temp.id('ca'), '{"preco_unitario":"2900","frete":"50","prazo_dias":"7","pagamento":"30 dias","pagamento_dias":"30","declarante":"Ana Souza","aceite":true}');
-- contato sem cadastro: CNPJ errado, CNPJ de quem já foi convidado, CNPJ novo
select pg_temp.erro($$select cmp_cotacao_enviar('$$ || pg_temp.id('cn') || $$', '{"tipo":"PJ","documento":"44555666000182","nome":"Energia Total","preco_unitario":"3100","prazo_dias":"5","declarante":"Marcos","aceite":true}')$$, 'CNPJ inválido', 'fornecedor sem cadastro: CNPJ com dígito errado é recusado');
select pg_temp.erro($$select cmp_cotacao_enviar('$$ || pg_temp.id('cx') || $$', '{"tipo":"PJ","documento":"11.222.333/0001-81","nome":"x","preco_unitario":"1","prazo_dias":"5","declarante":"Fulano","aceite":true}')$$, 'outro convite', 'CNPJ já convidado nesta cotação não entra por outro link');
select cmp_cotacao_enviar(pg_temp.id('cn'), '{"tipo":"PJ","documento":"44.555.666/0001-81","nome":"Energia Total Ltda","telefone":"2133334444","preco_unitario":"3100","prazo_dias":"5","pagamento":"À vista","declarante":"Marcos Lima","aceite":true}');
reset request.headers;

set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select pg_temp.ok((select rodada = 2 and preco_anterior = 3000 and origem = 'fornecedor' and declarante = 'Ana Souza' and anexo like '%/1.pdf' and enviada_ip = '200.10.20.30'
  from cmp_propostas where requisicao_id = pg_temp.id('r5')::bigint and fornecedor_id = pg_temp.id('fa')::uuid), 'reenvio vira nova rodada; guarda declarante, PDF e IP');
select pg_temp.ok((select cadastrado_por = '00000000-0000-0000-0000-0000000000d2' and cadastrado_nome = 'Rafael' and grupos = '{"Informática e tecnologia"}' and documento = '44555666000181'
  from cmp_fornecedores_lista() where nome = 'Energia Total Ltda'), 'fornecedor novo entra na base com quem convidou como responsável');
select pg_temp.ok((select count(*) = 1 from cmp_convites where codigo = pg_temp.id('cn') and fornecedor_id is not null and respondido_em is not null and aberto_em is not null), 'convite ligado ao fornecedor, aberto e respondido');
select pg_temp.erro('select cmp_salvar_proposta(' || pg_temp.id('r5') || ', ''' || pg_temp.id('fa') || ''', 1, 0, 0, 1, ''x'', 0, null, '''')', 'só ele altera', 'comprador não altera proposta enviada pelo fornecedor');
select pg_temp.ok((select count(*) = 1 from storage.objects where bucket_id = 'cmp-propostas'), 'comprador da unidade vê o PDF');
select pg_temp.como('00000000-0000-0000-0000-0000000000d5');
select pg_temp.ok((select count(*) = 0 from storage.objects where bucket_id = 'cmp-propostas'), 'outra unidade não vê o PDF');
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select pg_temp.erro('select cmp_excluir_proposta((select id from cmp_propostas where requisicao_id = ' || pg_temp.id('r5') || ' and origem = ''fornecedor'' limit 1))', 'motivo', 'excluir proposta do fornecedor exige motivo');
-- cancelar o convite fecha o link; prazo vencido também
select cmp_convite_cancelar((select id from cmp_convites where codigo = pg_temp.id('cx')));
select cmp_convite_prazo((select id from cmp_convites where codigo = pg_temp.id('ca')), current_date + 10);
reset role;
update cmp_convites set prazo = cmp_hoje() - 1 where codigo = pg_temp.id('cn');
set role anon; reset request.jwt.claim.sub;
select pg_temp.ok((select cmp_cotacao_ler(pg_temp.id('cx')) ->> 'situacao') = 'cancelado', 'convite cancelado aparece como cancelado');
select pg_temp.erro($$select cmp_cotacao_enviar('$$ || pg_temp.id('cx') || $$', '{"tipo":"PJ","documento":"55666777000181","nome":"y","preco_unitario":"1","prazo_dias":"5","declarante":"Fulano","aceite":true}')$$, 'cancelado', 'convite cancelado não recebe proposta');
select pg_temp.erro($$select cmp_cotacao_enviar('$$ || pg_temp.id('cn') || $$', '{"preco_unitario":"1","prazo_dias":"5","declarante":"Marcos","aceite":true}')$$, 'prazo para enviar', 'depois do prazo não recebe proposta');
select pg_temp.erro($$insert into storage.objects (bucket_id, name) values ('cmp-propostas', '$$ || pg_temp.id('cn') || $$/2.pdf')$$, 'row-level security', 'Storage: prazo vencido não recebe PDF');
reset role;
select pg_temp.ok(exists (select 1 from auditoria where acao = 'compras_proposta_enviada_fornecedor' and nome like '%(pelo link)' and ip = '200.10.20.30' and navegador = 'NavegadorTeste/1.0')
  and exists (select 1 from auditoria where acao = 'compras_fornecedor_cadastrado_link') and exists (select 1 from auditoria where acao = 'compras_convite_criado')
  and exists (select 1 from auditoria where acao = 'compras_convite_cancelado') and exists (select 1 from cmp_historico where acao = 'convite_aberto'),
  'ações do link vão para o histórico e a auditoria (com IP e navegador)');

-- ---------------------------------------------------------------- Monitor de Links (mon_)
reset role;
reset request.jwt.claim.sub;
create or replace function pg_temp.erro2(cmd text, trecho text, nome text) returns void language plpgsql as $$
begin
  begin execute cmd; exception when others then
    if sqlerrm ilike '%' || trecho || '%' then raise notice 'ok  %', nome; return; end if;
    raise exception 'FALHOU: % (erro diferente: %)', nome, sqlerrm;
  end;
  raise exception 'FALHOU: % (não deu erro)', nome;
end $$;
select pg_temp.ok((select count(*) = 1 from apps where id = 'monitor' and cartao_url = '/apps/monitor/ajuda/cartao.html'), 'app monitor cadastrado com cartão e manual');
select pg_temp.ok(mon_rtt_ms('12') = 12 and mon_rtt_ms('12ms') = 12 and mon_rtt_ms('1.5ms') = 1.5 and mon_rtt_ms('00:00:00.012') = 12
  and mon_rtt_ms('800us') = 0.8 and mon_rtt_ms('1ms500us') = 1.5 and mon_rtt_ms('lixo') is null, 'rtt do RouterOS em todos os formatos');
create temp table mids (k text primary key, v text);
grant all on mids to anon, authenticated;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
insert into mon_locais (id, nome, cliente) values ('30000000-0000-0000-0000-000000000001', 'Matriz', 'Cliente A'), ('30000000-0000-0000-0000-000000000002', 'Filial', 'Cliente B');
insert into mon_equipamentos (id, local_id, nome, modelo) values ('31000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000001', 'RB Matriz', 'hEX'),
  ('31000000-0000-0000-0000-000000000002', '30000000-0000-0000-0000-000000000002', 'RB Filial', 'hEX');
insert into mids select 'tok', mon_gerar_token('31000000-0000-0000-0000-000000000001');
insert into mids select 'tok2', mon_gerar_token('31000000-0000-0000-0000-000000000002');
insert into mon_acessos values ('00000000-0000-0000-0000-00000000000b', '30000000-0000-0000-0000-000000000001');
select pg_temp.ok((select length(v) = 64 from mids where k = 'tok'), 'token de 64 caracteres gerado pelo admin');
reset role;
select pg_temp.ok((select token_hash <> (select v from mids where k = 'tok') and token_fim = right((select v from mids where k = 'tok'), 4)
  from mon_equipamentos where id = '31000000-0000-0000-0000-000000000001'), 'banco guarda só o hash do token (e os 4 últimos)');
select pg_temp.ok(exists (select 1 from auditoria where acao = 'monitor_token_gerado'), 'geração de token auditada');

-- o roteador (anon) manda as medições
set role anon;
reset request.jwt.claim.sub;
select pg_temp.erro2('select mon_registrar(''' || repeat('x', 64) || ''', ''{"links":[]}'')', 'token inválido', 'token errado é recusado');
select pg_temp.erro2('select * from mon_amostras', 'permission', 'anon não lê medições');
select pg_temp.ok((mon_registrar((select v from mids where k = 'tok'),
  '{"v":1,"ros":"6.49.22 (long-term)","uptime":"3w2d","cpu":"7","links":[{"k":"principal","env":5,"ok":5,"rtt":"9ms"},{"k":"backup","env":5,"ok":5,"rtt":"22"}]}') ->> 'links')::int = 2,
  'roteador registra 2 links');
select pg_temp.ok((mon_registrar((select v from mids where k = 'tok'), '{"links":[{"k":"principal","env":5,"ok":0}]}') ->> 'motivo') = 'cedo', 'limite de 1 envio a cada 20 s');
reset role;
select pg_temp.ok((select count(*) = 2 and bool_and(status = 'ok') from mon_links where equipamento_id = '31000000-0000-0000-0000-000000000001'), 'links criados sozinhos com status ok');
select pg_temp.ok((select ros_versao = '6.49.22 (long-term)' and cpu = 7 from mon_equipamentos where id = '31000000-0000-0000-0000-000000000001'), 'versão e CPU do roteador gravadas');
-- link principal cai
update mon_equipamentos set ultimo_contato = now() - interval '1 minute';
set role anon;
select mon_registrar((select v from mids where k = 'tok'), '{"links":[{"k":"principal","env":5,"ok":0},{"k":"backup","env":5,"ok":4,"rtt":"300ms"}]}');
reset role;
select pg_temp.ok((select status from mon_links where chave = 'principal') = 'caido' and (select status from mon_links where chave = 'backup') = 'instavel'
  and (select count(*) = 1 from mon_quedas where tipo = 'link' and fim is null), 'link caído abre queda; perda/latência alta = instável');
-- volta
update mon_quedas set inicio = now() - interval '30 minutes' where tipo = 'link';
update mon_equipamentos set ultimo_contato = now() - interval '1 minute';
set role anon;
select mon_registrar((select v from mids where k = 'tok'), '{"links":[{"k":"principal","env":5,"ok":5,"rtt":"10"},{"k":"backup","env":5,"ok":5,"rtt":"20"}]}');
reset role;
select pg_temp.ok((select count(*) = 1 from mon_quedas where tipo = 'link' and fim is not null) and (select status from mon_links where chave = 'principal') = 'ok', 'link voltou fecha a queda');
select pg_temp.ok((select sum(amostras) = 6 and sum(no_ar) = 5 from mon_horas), 'resumo por hora acumula as amostras');
-- equipamento some
update mon_equipamentos set ultimo_contato = now() - interval '10 minutes' where id = '31000000-0000-0000-0000-000000000001';
select pg_temp.ok(mon_verificar() = 1, 'vigia acha 1 equipamento calado');
select pg_temp.ok((select sem_contato_desde is not null from mon_equipamentos where id = '31000000-0000-0000-0000-000000000001')
  and (select count(*) = 1 from mon_quedas where tipo = 'sem_contato' and fim is null), 'vigia marca "sem contato" e abre registro');
select pg_temp.ok(mon_verificar() = 0, 'vigia não duplica');
set role anon;
select mon_registrar((select v from mids where k = 'tok'), '{"links":[{"k":"principal","env":5,"ok":5,"rtt":"10"}]}');
reset role;
select pg_temp.ok((select sem_contato_desde is null from mon_equipamentos where id = '31000000-0000-0000-0000-000000000001')
  and (select count(*) = 0 from mon_quedas where fim is null), 'roteador voltou fecha o "sem contato"');
-- link que não existe (ex.: backup): "Monitorar: Não" encerra a queda em aberto, volta a "sem dados" e o roteador passa a ser ignorado nele
update mon_equipamentos set ultimo_contato = now() - interval '1 minute';
set role anon;
select mon_registrar((select v from mids where k = 'tok'), '{"links":[{"k":"principal","env":5,"ok":5,"rtt":"10"},{"k":"backup","env":5,"ok":0}]}');
reset role;
select pg_temp.ok((select count(*) = 1 from mon_quedas q join mon_links l on l.id = q.link_id where l.chave = 'backup' and q.fim is null), 'backup caído abre queda');
update mon_links set ativo = false where chave = 'backup';
select pg_temp.ok((select count(*) = 0 from mon_quedas q join mon_links l on l.id = q.link_id where l.chave = 'backup' and q.fim is null)
  and (select status = 'sem_dados' from mon_links where chave = 'backup'), 'link desligado: queda encerrada e status sem dados');
update mon_equipamentos set ultimo_contato = now() - interval '1 minute';
set role anon;
select mon_registrar((select v from mids where k = 'tok'), '{"links":[{"k":"principal","env":5,"ok":5,"rtt":"10"},{"k":"backup","env":5,"ok":0}]}');
reset role;
select pg_temp.ok((select count(*) = 0 from mon_quedas q join mon_links l on l.id = q.link_id where l.chave = 'backup' and q.fim is null)
  and (select status = 'sem_dados' from mon_links where chave = 'backup'), 'medição de link desligado é ignorada');
update mon_links set ativo = true where chave = 'backup';

-- avisos por e-mail (04/11/2026): fila só com destinatário, queda ≥ 5 min, depois a volta
select pg_temp.ok(not mon_avisos_tem(), 'sem destinatário não há aviso na fila');
update mon_equipamentos set ultimo_contato = now() - interval '1 minute';
set role anon;
select mon_registrar((select v from mids where k = 'tok'), '{"links":[{"k":"principal","env":5,"ok":0},{"k":"backup","env":5,"ok":5,"rtt":"10"}]}');
reset role;
insert into mon_avisos_destinos (email, local_id) values ('ti@cliente.com', '30000000-0000-0000-0000-000000000001'), ('noc@nervia.com.br', null);
select pg_temp.ok(exists (select 1 from auditoria where acao = 'monitor_aviso_destino_incluido' and detalhes ->> 'email' = 'noc@nervia.com.br'), 'destinatário incluído auditado');
select pg_temp.ok(not mon_avisos_tem(), 'queda com menos de 5 min não avisa');
update mon_quedas set inicio = now() - interval '6 minutes' where tipo = 'link' and fim is null;
select pg_temp.ok((select count(*) = 1 and min(x ->> 'evento') = 'caiu' and min(x ->> 'link') = 'principal'
  and min(x ->> 'emails') = '["noc@nervia.com.br", "ti@cliente.com"]'
  from jsonb_array_elements(mon_avisos_pendentes()) x), 'queda de 6 min entra na fila com os destinatários do local e os de todos');
select mon_aviso_marcar(array(select id from mon_quedas where fim is null), 'caiu', false);
select pg_temp.ok(mon_avisos_tem() and (select aviso_tentativas = 1 from mon_quedas where fim is null), 'falha soma tentativa e continua na fila');
select mon_aviso_marcar(array(select id from mon_quedas where fim is null), 'caiu', true);
select pg_temp.ok(not mon_avisos_tem() and (select aviso_inicio_em is not null and aviso_tentativas = 0 from mon_quedas where fim is null), 'aviso de queda enviado sai da fila');
update mon_equipamentos set ultimo_contato = now() - interval '1 minute';
set role anon;
select mon_registrar((select v from mids where k = 'tok'), '{"links":[{"k":"principal","env":5,"ok":5,"rtt":"10"},{"k":"backup","env":5,"ok":5,"rtt":"10"}]}');
reset role;
select pg_temp.ok((select count(*) = 1 and min(x ->> 'evento') = 'voltou' from jsonb_array_elements(mon_avisos_pendentes()) x), 'volta entra na fila');
select mon_aviso_marcar(array(select (x ->> 'queda_id')::bigint from jsonb_array_elements(mon_avisos_pendentes()) x), 'voltou', true);
select pg_temp.ok(not mon_avisos_tem(), 'aviso de volta enviado sai da fila');
-- queda curta (caiu e voltou antes de 5 min) não gera nenhum e-mail
update mon_equipamentos set ultimo_contato = now() - interval '1 minute';
set role anon;
select mon_registrar((select v from mids where k = 'tok'), '{"links":[{"k":"principal","env":5,"ok":0},{"k":"backup","env":5,"ok":5,"rtt":"10"}]}');
reset role;
update mon_equipamentos set ultimo_contato = now() - interval '1 minute';
set role anon;
select mon_registrar((select v from mids where k = 'tok'), '{"links":[{"k":"principal","env":5,"ok":5,"rtt":"10"},{"k":"backup","env":5,"ok":5,"rtt":"10"}]}');
reset role;
update mon_quedas set inicio = now() - interval '3 minutes' where aviso_inicio_em is null;
select pg_temp.ok(not mon_avisos_tem(), 'queda curta não avisa nem a volta');
-- roteador sem contato também avisa (só para o destinatário de todos, no outro local)
update mon_equipamentos set ultimo_contato = now() - interval '10 minutes' where id = '31000000-0000-0000-0000-000000000002';
select mon_verificar();
select pg_temp.ok((select count(*) = 1 and min(x ->> 'tipo') = 'sem_contato' and min(x ->> 'emails') = '["noc@nervia.com.br"]'
  from jsonb_array_elements(mon_avisos_pendentes()) x), 'sem contato entra na fila, só com o destinatário de todos os locais');
update mon_quedas set aviso_inicio_em = now(), aviso_fim_em = now(), fim = coalesce(fim, now()) where tipo = 'sem_contato';
update mon_equipamentos set sem_contato_desde = null where id = '31000000-0000-0000-0000-000000000002';
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 0 from mon_avisos_destinos), 'cliente não vê os destinatários');
select pg_temp.erro2('select mon_avisos_pendentes()', 'permission', 'cliente não lê a fila');
select pg_temp.erro2('select mon_aviso_marcar(''{1}'', ''caiu'', true)', 'permission', 'cliente não marca aviso');
select pg_temp.erro2('update mon_quedas set aviso_inicio_em = now()', 'permission', 'cliente não altera o controle do aviso');
reset role;
reset request.jwt.claim.sub;

-- alertas da rede mandados pelo roteador (Monitor 1.4, 09/12/2026): DHCP desconhecido vira e-mail, repetido em 6 h não
select pg_temp.ok(not mon_avisos_tem(), 'eventos: fila vazia antes do alerta');
set role anon;
select pg_temp.erro2('select mon_evento(''' || repeat('x', 64) || ''', ''{"tipo":"dhcp_clandestino"}'')', 'token inválido', 'eventos: token errado é recusado');
select pg_temp.erro2('select mon_evento((select v from mids where k = ''tok''), ''{"tipo":"qualquer"}'')', 'tipo de alerta inválido', 'eventos: tipo desconhecido é recusado');
select pg_temp.ok((mon_evento((select v from mids where k = 'tok'), '{"tipo":"dhcp_clandestino","detalhe":"C8:3A:35:31:D3:50 \n "}') ->> 'avisa')::boolean,
  'eventos: roteador registra o alerta de DHCP (mesmo logo depois do envio das medições)');
select pg_temp.ok(not (mon_evento((select v from mids where k = 'tok'), '{"tipo":"dhcp_clandestino","detalhe":"C8:3A:35:31:D3:50"}') ->> 'avisa')::boolean,
  'eventos: o mesmo alerta 1 h depois fica só registrado (sem e-mail)');
select pg_temp.erro2('select * from mon_eventos', 'permission', 'eventos: anon não lê os alertas');
reset role;
select pg_temp.ok((select count(*) = 2 and min(detalhe) = 'C8:3A:35:31:D3:50' and count(*) filter (where repetido) = 1 from mon_eventos), 'eventos: detalhe limpo e repetição marcada');
select pg_temp.ok(mon_avisos_tem() and (select count(*) = 1 and min(x ->> 'tipo') = 'dhcp_clandestino' and min(x ->> 'local') = 'Matriz'
  and min(x ->> 'emails') = '["noc@nervia.com.br", "ti@cliente.com"]' from jsonb_array_elements(mon_eventos_pendentes()) x),
  'eventos: alerta entra na fila na hora, com os destinatários do local e os de todos');
select pg_temp.ok((select count(*) = 0 from jsonb_array_elements(mon_avisos_pendentes())), 'eventos: a fila das quedas não muda');
select mon_evento_marcar(array(select (x ->> 'evento_id')::bigint from jsonb_array_elements(mon_eventos_pendentes()) x), false);
select pg_temp.ok(mon_avisos_tem() and (select max(aviso_tentativas) = 1 from mon_eventos), 'eventos: falha soma tentativa e continua na fila');
select mon_evento_marcar(array(select (x ->> 'evento_id')::bigint from jsonb_array_elements(mon_eventos_pendentes()) x), true);
select pg_temp.ok(not mon_avisos_tem(), 'eventos: aviso enviado sai da fila');
update mon_eventos set em = em - interval '7 hours';
set role anon;
select pg_temp.ok((mon_evento((select v from mids where k = 'tok'), '{"tipo":"dhcp_clandestino","detalhe":"C8:3A:35:31:D3:50"}') ->> 'avisa')::boolean,
  'eventos: passadas 6 h, o mesmo alerta avisa de novo (lembrete)');
select pg_temp.ok((mon_evento((select v from mids where k = 'tok'), '{"tipo":"dhcp_clandestino","detalhe":"AA:BB:CC:00:11:22"}') ->> 'avisa')::boolean,
  'eventos: outro aparelho avisa na hora');
reset role;
update mon_eventos set aviso_em = now() where aviso_em is null and not repetido;
-- limite de 20 por hora por equipamento
set role anon;
select mon_evento((select v from mids where k = 'tok'), '{"tipo":"loop","detalhe":"x"}') from generate_series(1, 18);
select pg_temp.ok((mon_evento((select v from mids where k = 'tok'), '{"tipo":"loop","detalhe":"y"}') ->> 'motivo') = 'limite', 'eventos: no máximo 20 alertas por hora por equipamento');
reset role;
update mon_eventos set aviso_em = now() where aviso_em is null;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) > 0 from mon_eventos), 'eventos: cliente com acesso ao local vê os alertas');
select pg_temp.erro2('select mon_eventos_pendentes()', 'permission', 'eventos: cliente não lê a fila');
select pg_temp.erro2('select mon_evento_marcar(''{1}'', true)', 'permission', 'eventos: cliente não marca aviso');
select pg_temp.erro2('update mon_eventos set aviso_em = now()', 'permission', 'eventos: cliente não altera o alerta');
reset role;
reset request.jwt.claim.sub;

-- estado do equipamento (Monitor 1.5, 25/12/2026): portas, tráfego e nº de dispositivos
set role anon;
select pg_temp.erro2('select mon_estado(''' || repeat('x', 64) || ''', ''{"portas":[],"wan":[]}'')', 'token inválido', 'estado: token errado é recusado');
select pg_temp.erro2('select mon_estado((select v from mids where k = ''tok''), ''{"wan":[]}'')', 'dados inválidos', 'estado: sem a lista de portas é recusado');
select pg_temp.ok((mon_estado((select v from mids where k = 'tok'), '{"portas":[{"n":"WAN","d":"ether1","r":"true","x":"false","v":"1Gbps"},{"n":"ether2","d":"ether2","r":"false","x":"true","v":""}],"wan":[{"k":"principal","i":"WAN","rx":"1 000 000","tx":"500000"},{"k":"backup","i":"ether2","rx":"10","tx":"10"}],"dhcp":"1","disp":"12"}') ->> 'ok')::boolean,
  'estado: roteador manda portas, contadores e dispositivos');
select pg_temp.ok((mon_estado((select v from mids where k = 'tok'), '{"portas":[],"wan":[]}') ->> 'motivo') = 'cedo', 'estado: no máximo 1 envio a cada 20 s');
select pg_temp.erro2('select * from mon_estado_atual', 'permission', 'estado: anon não lê');
reset role;
select pg_temp.ok((select dispositivos = 12 and jsonb_array_length(portas) = 2 and portas -> 0 = '{"n":"WAN","d":"ether1","r":true,"x":false,"v":"1Gbps"}'
  and trafego -> 0 -> 'rx' = 'null' from mon_estado_atual) and (select count(*) = 0 from mon_trafego), 'estado: 1º envio só guarda os contadores');
-- 60 s depois: 7,5 MB recebidos = 1 Mbps; 3,75 MB enviados = 0,5 Mbps (o backup soma 80 bps)
update mon_estado_atual set em = now() - interval '60 seconds';
set role anon;
select mon_estado((select v from mids where k = 'tok'), '{"portas":[{"n":"WAN","d":"ether1","r":"true"}],"wan":[{"k":"principal","i":"WAN","rx":"8500000","tx":"4250000"},{"k":"backup","i":"ether2","rx":"610","tx":"10"}],"dhcp":"0","disp":"0"}');
reset role;
select pg_temp.ok((select abs((trafego -> 0 ->> 'rx')::numeric - 1000000) < 20000 and abs((trafego -> 0 ->> 'tx')::numeric - 500000) < 10000 and dispositivos is null from mon_estado_atual),
  'estado: velocidade pela diferença dos contadores; sem DHCP no roteador, dispositivos vazio');
-- roteador reiniciou: contador menor não vira tráfego negativo
update mon_estado_atual set em = now() - interval '60 seconds';
set role anon;
select mon_estado((select v from mids where k = 'tok'), '{"portas":[],"wan":[{"k":"principal","i":"WAN","rx":"100","tx":"100"}]}');
reset role;
select pg_temp.ok((select trafego -> 0 -> 'rx' = 'null' from mon_estado_atual) and (select count(*) = 2 from mon_trafego), 'estado: contador zerado espera o próximo envio');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 1 from (select portas, trafego, dispositivos from mon_estado_atual) x), 'estado: cliente com acesso ao local vê');
select pg_temp.ok((select count(*) = 1 and abs(sum(rx) - 1000080) < 20000 and abs(sum(tx) - 500000) < 10000 from mon_trafego_serie('31000000-0000-0000-0000-000000000001', 1)), 'estado: a série soma os links');
select pg_temp.erro2('select contadores from mon_estado_atual', 'permission', 'estado: contadores não vão para a tela');
select pg_temp.erro2('select * from mon_trafego', 'permission', 'estado: tráfego só pela série');
select pg_temp.erro2('update mon_estado_atual set dispositivos = 1', 'permission', 'estado: cliente não altera');
reset role;
reset request.jwt.claim.sub;
-- equipamento de outro local: o cliente não vê nem o estado nem a série
insert into mon_estado_atual (equipamento_id) values ('31000000-0000-0000-0000-000000000002');
insert into mon_trafego (equipamento_id, chave, rx_bps, tx_bps) values ('31000000-0000-0000-0000-000000000002', 'principal', 1, 1);
insert into mon_trafego (equipamento_id, chave, em, rx_bps, tx_bps) values ('31000000-0000-0000-0000-000000000002', 'principal', now() - interval '16 days', 1, 1);
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(equipamento_id) = 1 from mon_estado_atual) and (select count(*) = 0 from mon_trafego_serie('31000000-0000-0000-0000-000000000002', 24)),
  'estado: cliente não vê equipamento de outro local');
reset role;
reset request.jwt.claim.sub;
select mon_limpar();
select pg_temp.ok((select count(*) = 0 from mon_trafego where em < now() - interval '15 days') and (select count(*) = 3 from mon_trafego), 'estado: limpeza tira o tráfego com mais de 15 dias');

-- aparelhos monitorados pelo IP (Monitor 1.6, 29/12/2026)
delete from mon_avisos_destinos;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
insert into mon_aparelhos (equipamento_id, nome, ip, tipo) values ('31000000-0000-0000-0000-000000000001', 'Câmera entrada', '192.168.10.50', 'camera'),
  ('31000000-0000-0000-0000-000000000001', 'Gravador', '192.168.10.51', 'gravador'), ('31000000-0000-0000-0000-000000000002', 'Outro local', '10.0.0.9', 'outro');
insert into mids select 'ap' || row_number() over (order by id), id::text from mon_aparelhos;
select pg_temp.erro2('insert into mon_aparelhos (equipamento_id, nome, ip) values (''31000000-0000-0000-0000-000000000001'', ''x'', ''8.8.8.8'')', 'check', 'aparelhos: só IP interno');
select pg_temp.erro2('insert into mon_aparelhos (equipamento_id, nome, ip) values (''31000000-0000-0000-0000-000000000001'', ''x'', ''192.168.10.0/24'')', 'check', 'aparelhos: rede inteira não');
select pg_temp.erro2('insert into mon_aparelhos (equipamento_id, nome, ip) values (''31000000-0000-0000-0000-000000000001'', ''x'', ''192.168.10.50'')', 'duplicate', 'aparelhos: IP repetido no mesmo roteador');
select pg_temp.erro2('update mon_aparelhos set status = ''ok''', 'permission', 'aparelhos: nem o admin altera a situação');
select pg_temp.erro2('insert into mon_aparelhos (equipamento_id, nome, ip) select ''31000000-0000-0000-0000-000000000002'', ''n'' || i, (''10.0.1.'' || i)::inet from generate_series(1, 20) i', '20 aparelhos', 'aparelhos: até 20 por roteador');
insert into mon_avisos_destinos (email) values ('ap@nervia.com.br');
reset role; reset request.jwt.claim.sub;
select pg_temp.ok((select count(*) = 3 from auditoria where acao = 'monitor_aparelho_criado'), 'aparelhos: cadastro auditado');
update mon_estado_atual set em = now() - interval '60 seconds';
set role anon;
select pg_temp.ok((mon_estado((select v from mids where k = 'tok'), '{"portas":[],"wan":[]}') ->> 'aparelhos')
  = (select 'aps:' || a.v || '=192.168.10.50;' || b.v || '=192.168.10.51;fim' from mids a, mids b where a.k = 'ap1' and b.k = 'ap2'), 'aparelhos: a resposta do estado leva a lista só deste roteador');
select pg_temp.erro2('select mon_ping(''' || repeat('x', 64) || ''', ''{"a":[]}'')', 'token inválido', 'aparelhos: token errado é recusado');
select pg_temp.erro2('select * from mon_aparelhos', 'permission', 'aparelhos: anon não lê');
reset role;
create function pg_temp.ping(a int, b int) returns jsonb language plpgsql as $$ begin
  update mon_estado_atual set ping_em = now() - interval '60 seconds';
  return mon_ping((select v from mids where k = 'tok'), jsonb_build_object('a', jsonb_build_array(
    jsonb_build_object('id', (select v from mids where k = 'ap1'), 'ok', a::text), jsonb_build_object('id', (select v from mids where k = 'ap2'), 'ok', b::text),
    jsonb_build_object('id', (select v from mids where k = 'ap3'), 'ok', '0'), jsonb_build_object('id', 'x', 'ok', 'y')))); end $$;
select pg_temp.ok(pg_temp.ping(3, 3) ->> 'aparelhos' = '2', 'aparelhos: só os 2 deste roteador são contados');
select pg_temp.ok((select count(*) = 2 from mon_aparelhos where status = 'ok')
  and (select ultimo_em is null from mon_aparelhos where nome = 'Outro local'), 'aparelhos: no ar; id de outro roteador é ignorado');
select pg_temp.ok((mon_ping((select v from mids where k = 'tok'), '{"a":[]}') ->> 'motivo') = 'cedo', 'aparelhos: no máximo 1 envio a cada 20 s');
select pg_temp.ping(0, 1);
select pg_temp.ok((select status = 'ok' and falhas = 1 from mon_aparelhos where nome = 'Câmera entrada') and (select count(*) = 0 from mon_aparelho_quedas), 'aparelhos: 1 falha ainda não é queda');
update mon_aparelhos set falha_desde = now() - interval '1 minute' where nome = 'Câmera entrada';
select pg_temp.ping(0, 1);
select pg_temp.ok((select status = 'fora' and status_desde < now() - interval '50 seconds' from mon_aparelhos where nome = 'Câmera entrada')
  and (select count(*) = 1 from mon_aparelho_quedas where fim is null and inicio < now() - interval '50 seconds'), 'aparelhos: 2 falhas seguidas = fora do ar desde a 1ª');
select pg_temp.ok((select count(*) = 0 from _mon_aparelhos_fila()), 'aparelhos: sem aviso antes de 5 min');
update mon_aparelho_quedas set inicio = now() - interval '6 minutes';
select pg_temp.ok((select count(*) = 1 and min(link) = 'Câmera entrada' and min(evento) = 'caiu' and min(ip) = '192.168.10.50' and min(emails[1]) = 'ap@nervia.com.br' from _mon_aparelhos_fila()) and mon_avisos_tem(), 'aparelhos: com 5 min entra na fila');
update mon_aparelhos set avisar = false where nome = 'Câmera entrada';
select pg_temp.ok((select count(*) = 0 from _mon_aparelhos_fila()) and (select status = 'fora' from mon_aparelhos where nome = 'Câmera entrada'), 'aparelhos: aviso desligado não avisa e mantém a situação');
update mon_aparelhos set avisar = true where nome = 'Câmera entrada';
update mon_aparelhos set ultimo_em = now() - interval '6 minutes';
select pg_temp.ok((select count(*) = 0 from _mon_aparelhos_fila()), 'aparelhos: sem medição recente (roteador sem contato) não avisa');
select pg_temp.ping(0, 0);
select pg_temp.ok((select count(*) = 1 from mon_aparelho_quedas) and (select status = 'sem_dados' and falhas = 1 from mon_aparelhos where nome = 'Gravador'), 'aparelhos: depois da pausa a contagem recomeça e a queda não duplica');
select pg_temp.ok(mon_aparelho_aviso_marcar(array(select id from mon_aparelho_quedas), 'caiu', true) = 1, 'aparelhos: aviso marcado');
select pg_temp.ok((select count(*) = 0 from _mon_aparelhos_fila()), 'aparelhos: avisado uma vez só');
select pg_temp.ping(2, 3);
select pg_temp.ok((select fim is not null from mon_aparelho_quedas) and (select evento = 'voltou' from _mon_aparelhos_fila()), 'aparelhos: respondeu = queda encerrada e aviso de volta');
select mon_aparelho_aviso_marcar(array(select id from mon_aparelho_quedas), 'voltou', true);
select pg_temp.ping(0, 3); select pg_temp.ping(0, 3);
update mon_aparelho_quedas set aviso_inicio_em = now() where fim is null;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
update mon_aparelhos set ip = '192.168.10.60' where nome = 'Câmera entrada';
reset role;
select pg_temp.ok((select status = 'sem_dados' and ultimo_em is null from mon_aparelhos where nome = 'Câmera entrada') and (select count(*) = 0 from mon_aparelho_quedas where fim is null)
  and (select count(*) = 0 from _mon_aparelhos_fila()) and exists (select 1 from auditoria where acao = 'monitor_aparelho_alterado' and detalhes -> 'depois' ->> 'ip' = '192.168.10.60'),
  'aparelhos: trocar o IP recomeça, sem aviso de volta, e é auditado');
select pg_temp.ok((select count(*) = 0 from auditoria where acao = 'monitor_aparelho_alterado' and detalhes -> 'antes' = detalhes -> 'depois'), 'aparelhos: medição não vai para a auditoria');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 2 from mon_aparelhos) and (select count(*) = 2 from mon_aparelho_quedas), 'aparelhos: cliente vê só os do local dele');
select pg_temp.erro2('insert into mon_aparelhos (equipamento_id, nome, ip) values (''31000000-0000-0000-0000-000000000001'', ''x'', ''192.168.10.99'')', 'row-level', 'aparelhos: cliente não cadastra');
select pg_temp.erro2('update mon_aparelho_quedas set fim = null', 'permission', 'aparelhos: ninguém altera as quedas pela tela');
delete from mon_aparelhos;
reset role;
select pg_temp.ok((select count(*) = 3 from mon_aparelhos), 'aparelhos: cliente não exclui');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
delete from mon_aparelhos;
reset role; reset request.jwt.claim.sub;
select pg_temp.ok((select count(*) = 0 from mon_aparelho_quedas) and (select count(*) = 3 from auditoria where acao = 'monitor_aparelho_excluido'), 'aparelhos: excluir leva o histórico e é auditado');
delete from mon_avisos_destinos;

-- cliente
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 1 from mon_locais) and (select count(*) = 1 from mon_equipamentos) and (select count(*) = 2 from mon_links), 'cliente vê só o local liberado');
select pg_temp.erro2('select token_hash from mon_equipamentos', 'permission', 'cliente não lê o hash do token');
select pg_temp.erro2('select mon_gerar_token(''31000000-0000-0000-0000-000000000001'')', 'Só a equipe Nervia', 'cliente não gera token');
select pg_temp.erro2('update mon_links set status = ''ok''', 'permission', 'cliente não altera status');
select pg_temp.erro2('insert into mon_amostras (link_id, no_ar, perda) select id, true, 0 from mon_links limit 1', 'permission', 'cliente não inventa medição');
select pg_temp.ok((select count(*) = 2 and min(quedas) >= 0 and bool_and(disponibilidade between 0 and 100)
  from mon_relatorio('30000000-0000-0000-0000-000000000001', now() - interval '30 days', now())), 'relatório do local liberado');
select pg_temp.ok((select count(*) = 0 from mon_relatorio('30000000-0000-0000-0000-000000000002', now() - interval '30 days', now())), 'relatório de local não liberado vem vazio');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from mon_locais) and (select count(*) = 0 from mon_quedas), 'login sem acesso não vê nada');
reset role;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- Compras: melhorias de 20/10/2026
-- base única do SISTEMA: outra empresa usa o fornecedor e vê a nota, sem quem cadastrou, sem observações e sem os avais
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000000d5');
select pg_temp.ok((select cadastrado_nome = '' and cadastrado_por is null and cadastrado_unidade is null and not mesma_empresa
  and nota = 4.5 and avaliacoes = 1 and unidades_avaliacao = '{}' and avais = '[]'::jsonb from cmp_fornecedores_lista() where nome = 'Forn B'),
  'outra empresa vê o fornecedor e a nota, sem quem cadastrou e sem os avais');
select pg_temp.ok((select count(*) = 0 from cmp_avaliacoes) and (select count(*) = 0 from cmp_avais), 'outra empresa não lê avaliações (com avaliador) nem avais');
select pg_temp.ok((select count(*) = 1 and min(media) = 4.5 and min(comentario) = 'Entregou antes do prazo' from cmp_avaliacoes_fornecedor(pg_temp.id('fb')::uuid)),
  'avaliações anônimas (nota e comentário, sem quem avaliou)');
select pg_temp.erro($$select cmp_salvar_fornecedor(null, 'PJ', '11222333000181', 'Dup', '{}', '', '', '', null, '', '20000000-0000-0000-0000-000000000002')$$,
  'já está na base de fornecedores: Forn A. Use', 'CNPJ repetido de outra empresa: não diz quem cadastrou');
-- primeira compra conta por empresa: Forn B já foi comprado pelo Itaipu, mas é novo para o Park Sul
insert into cmp_requisicoes (unidade_id, grupo, titulo, quantidade) values ('20000000-0000-0000-0000-000000000002', 'Informática e tecnologia', 'Cabo Park Sul', 1);
insert into ids select 'ps1', max(id)::text from cmp_requisicoes;
select cmp_salvar_proposta(pg_temp.id('ps1')::bigint, pg_temp.id('fb')::uuid, 300, 0, 0, 2, 'À vista', 0, null, '');
select cmp_salvar_proposta(pg_temp.id('ps1')::bigint, pg_temp.id('fa')::uuid, 350, 0, 0, 2, 'À vista', 0, null, '');
select cmp_salvar_proposta(pg_temp.id('ps1')::bigint, pg_temp.id('fc')::uuid, 360, 0, 0, 2, 'À vista', 0, null, '');
select cmp_escolher(pg_temp.id('ps1')::bigint, (select id from cmp_propostas where requisicao_id = pg_temp.id('ps1')::bigint and fornecedor_id = pg_temp.id('fb')::uuid), '');
insert into ids values ('al_ps1', cmp_enviar_aprovacao(pg_temp.id('ps1')::bigint));
select pg_temp.ok(pg_temp.id('al_ps1') = 'gerente' and (select fornecedor_novo from cmp_requisicoes where id = pg_temp.id('ps1')::bigint),
  'primeira compra por empresa: fornecedor usado por outra empresa ainda é novo (vai ao Gerente)');
-- mesma empresa (duas unidades com o mesmo nome de empresa): vê quem cadastrou e os avais; avaliação continua anônima
reset role;
update cmp_unidades set empresa = 'Grupo Teste' where nome in ('Multicenter Itaipu', 'Filial Park Sul');
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000000d5');
select pg_temp.ok((select cadastrado_nome = 'Rafael' and mesma_empresa and jsonb_array_length(avais) = 1 and unidades_avaliacao = '{}' and compras_empresa = 2
  from cmp_fornecedores_lista() where nome = 'Forn B'), 'outra unidade da mesma empresa vê quem cadastrou e os avais; avaliação anônima');
reset role;
update cmp_unidades set empresa = '' where nome in ('Multicenter Itaipu', 'Filial Park Sul');
select pg_temp.ok((select count(*) = 2 from cmp_historico where acao = 'regras_alteradas' and texto like '%empresa Grupo Teste%'), 'mudança de empresa da unidade fica no histórico');
set role authenticated;

-- dispensa de certidões pelo Gerente, por compra
select pg_temp.como('00000000-0000-0000-0000-0000000000d1');
insert into cmp_requisicoes (unidade_id, grupo, titulo, quantidade) values (pg_temp.id('itaipu')::uuid, 'Informática e tecnologia', 'Teclado', 1);
insert into ids select 'r6', max(id)::text from cmp_requisicoes;
insert into cmp_requisicoes (unidade_id, grupo, titulo, quantidade) values (pg_temp.id('itaipu')::uuid, 'Informática e tecnologia', 'Monitor', 1);
insert into ids select 'r7', max(id)::text from cmp_requisicoes;
select pg_temp.erro('select cmp_dispensar_certidoes(' || pg_temp.id('r7') || ', ''' || pg_temp.id('fv') || ''', ''Compra pequena e única.'')', 'precisa ser: gerente', 'só o Gerente dispensa certidões');
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select pg_temp.erro('select cmp_salvar_proposta(' || pg_temp.id('r7') || ', ''' || pg_temp.id('fv') || ''', 1, 0, 0, 1, ''x'', 0, null, '''')', 'peça ao Gerente a dispensa', 'certidão vencida: mensagem indica a dispensa');
select pg_temp.como('00000000-0000-0000-0000-0000000000d3');
select pg_temp.erro('select cmp_dispensar_certidoes(' || pg_temp.id('r7') || ', ''' || pg_temp.id('fv') || ''', ''curto'')', 'motivo', 'dispensa exige motivo');
select pg_temp.erro('select cmp_dispensar_certidoes(' || pg_temp.id('r7') || ', ''' || pg_temp.id('fa') || ''', ''Compra pequena e única.'')', 'estão em dia', 'não dispensa certidão em dia');
select cmp_dispensar_certidoes(pg_temp.id('r7')::bigint, pg_temp.id('fv')::uuid, 'Compra pequena e única, entrega imediata.');
select pg_temp.erro('select cmp_dispensar_certidoes(' || pg_temp.id('r7') || ', ''' || pg_temp.id('fv') || ''', ''Compra pequena e única.'')', 'já foram dispensadas', 'dispensa não se repete');
select pg_temp.ok((select count(*) = 1 and min(por_nome) = 'Sonia' from cmp_dispensas where requisicao_id = pg_temp.id('r7')::bigint)
  and (select count(*) = 1 from cmp_historico where acao = 'certidoes_dispensadas' and texto like 'Gerente dispensou as certidões de Forn Vencido%'), 'dispensa registrada (quem, motivo) e no histórico');
select pg_temp.erro('insert into cmp_dispensas (requisicao_id, fornecedor_id, motivo) values (' || pg_temp.id('r6') || ', ''' || pg_temp.id('fv') || ''', ''x'')', 'permission', 'dispensa não é gravada direto pela tela');
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select pg_temp.erro('select cmp_salvar_proposta(' || pg_temp.id('r6') || ', ''' || pg_temp.id('fv') || ''', 1, 0, 0, 1, ''x'', 0, null, '''')', 'venceram', 'a dispensa vale só para a compra em que foi dada');
select cmp_salvar_proposta(pg_temp.id('r7')::bigint, pg_temp.id('fv')::uuid, 900, 0, 0, 2, 'À vista', 0, null, '');
select cmp_excecao(pg_temp.id('r7')::bigint, 'Único fornecedor com o modelo em estoque.');
select cmp_escolher(pg_temp.id('r7')::bigint, (select id from cmp_propostas where requisicao_id = pg_temp.id('r7')::bigint), '');
insert into ids values ('al_r7', cmp_enviar_aprovacao(pg_temp.id('r7')::bigint));
select pg_temp.ok(pg_temp.id('al_r7') = 'gerente'
  and (select count(*) = 1 from cmp_historico where requisicao_id = pg_temp.id('r7')::bigint and acao = 'enviada_aprovacao' and texto like '%dispensadas pelo Gerente%'),
  'com a dispensa, a proposta entra e a compra segue para aprovação (aviso no histórico)');
select pg_temp.como('00000000-0000-0000-0000-0000000000d5');
select pg_temp.ok((select count(*) = 0 from cmp_dispensas), 'outra unidade não lê as dispensas');

-- compra pela internet
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select pg_temp.erro('select cmp_salvar_proposta_internet(' || pg_temp.id('r6') || ', null, ''Mercado Livre'', ''mercadolivre.com.br/x'', '''', 80, 0, 0, 5, ''À vista'', 0, null, '''')', 'link do produto', 'internet: link precisa ser endereço completo');
select pg_temp.erro('select cmp_salvar_proposta_internet(' || pg_temp.id('r6') || ', null, '''', ''https://www.mercadolivre.com.br/x'', '''', 80, 0, 0, 5, ''À vista'', 0, null, '''')', 'Informe o site', 'internet: site obrigatório');
insert into ids select 'pi', cmp_salvar_proposta_internet(pg_temp.id('r6')::bigint, null, 'Mercado Livre', 'https://www.mercadolivre.com.br/teclado-abnt2', 'Loja Tech', 85, 0, 0, 5, 'À vista', 0, null, '')::text;
select cmp_salvar_proposta_internet(pg_temp.id('r6')::bigint, pg_temp.id('pi')::bigint, 'Mercado Livre', 'https://www.mercadolivre.com.br/teclado-abnt2', 'Loja Tech', 80, 0, 0, 5, 'À vista', 0, null, '');
select pg_temp.ok((select fornecedor_id is null and origem = 'internet' and rodada = 2 and preco_anterior = 85 and vendedor = 'Loja Tech' from cmp_propostas where id = pg_temp.id('pi')::bigint),
  'proposta da internet sem fornecedor, com site, link e vendedor; re-cotação guarda o preço anterior');
insert into ids select 'pi2', cmp_salvar_proposta_internet(pg_temp.id('r6')::bigint, null, 'Amazon', 'https://www.amazon.com.br/dp/B000', '', 95, 0, 0, 3, 'À vista', 0, null, '')::text;
select cmp_excluir_proposta(pg_temp.id('pi2')::bigint, null);
select pg_temp.ok((select count(*) = 1 from cmp_historico where acao = 'proposta_excluida' and texto = 'Proposta de Internet — Amazon excluída.'), 'exclui proposta da internet');
select cmp_salvar_proposta(pg_temp.id('r6')::bigint, pg_temp.id('fa')::uuid, 100, 0, 0, 2, 'À vista', 0, null, '');
select cmp_salvar_proposta(pg_temp.id('r6')::bigint, pg_temp.id('fb')::uuid, 110, 0, 0, 2, 'À vista', 0, null, '');
select cmp_escolher(pg_temp.id('r6')::bigint, pg_temp.id('pi')::bigint, '');
insert into ids values ('al_r6', cmp_enviar_aprovacao(pg_temp.id('r6')::bigint));
select pg_temp.ok(pg_temp.id('al_r6') = 'gerente'
  and (select compra_internet and not fornecedor_novo and status = 'aprovacao' from cmp_requisicoes where id = pg_temp.id('r6')::bigint),
  'internet: menor preço e barata, mesmo assim vai ao Gerente (nunca automática)');
select pg_temp.como('00000000-0000-0000-0000-0000000000d3');
insert into ids values ('de_r6', cmp_decidir(pg_temp.id('r6')::bigint, true, '', true));
select pg_temp.ok(pg_temp.id('de_r6') = 'aprovada'
  and (select count(*) = 1 from cmp_historico where requisicao_id = pg_temp.id('r6')::bigint and texto like 'Aprovada pelo Gerente (aval à compra pela internet)%'),
  'Gerente dá o aval à compra pela internet ao aprovar');
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select cmp_emitir_pedido(pg_temp.id('r6')::bigint);
select cmp_marcar_entregue(pg_temp.id('r6')::bigint);
select pg_temp.como('00000000-0000-0000-0000-0000000000d3');
select cmp_avaliar(pg_temp.id('r6')::bigint, 4, 4, 5, 3, 'Chegou rápido');
select pg_temp.ok((select status = 'concluida' from cmp_requisicoes where id = pg_temp.id('r6')::bigint)
  and (select fornecedor_id is null from cmp_avaliacoes where requisicao_id = pg_temp.id('r6')::bigint), 'compra pela internet avaliada e concluída');
reset role;
select pg_temp.erro('insert into cmp_propostas (requisicao_id, origem, site, link, preco_unitario, prazo_dias) values (' || pg_temp.id('r6') || ', ''internet'', ''ML'', ''javascript:alert(1)'', 1, 1)',
  'cmp_propostas_internet', 'banco recusa link que não é http(s)');
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- Compras: Oportunidades para fornecedores (22/10/2026)
grant all on ids to anon;
set role anon;
set request.headers = '{"x-forwarded-for":"200.50.60.70","user-agent":"NavegadorForn/2.0"}';
select pg_temp.ok((select jsonb_array_length(x -> 'grupos') = 22 and x -> 'empresas' = 'null'::jsonb and jsonb_array_length(x -> 'lista_ufs') = 27
  from cmp_vitrine_fornecedores() x), 'página pública: grupos e estados; número de empresas só a partir de 3 (não identifica)');
select pg_temp.erro($$select cmp_solicitar_cadastro('{"tipo":"PJ","documento":"77888999000182","nome":"Tec Sul","email":"a@b.com","telefone":"21999990000","grupos":["Informática e tecnologia"],"aceite":true}')$$,
  'CNPJ inválido', 'cadastro: CNPJ com dígito errado recusado');
select pg_temp.erro($$select cmp_solicitar_cadastro('{"tipo":"PJ","documento":"77888999000181","nome":"Tec Sul","email":"a@b.com","telefone":"21999990000","grupos":["Informática e tecnologia"]}')$$,
  'aceita as condições', 'cadastro: exige o aceite das condições');
select pg_temp.erro($$select cmp_solicitar_cadastro('{"tipo":"PJ","documento":"77888999000181","nome":"Tec Sul","email":"a@b.com","telefone":"21999990000","grupos":[],"aceite":true}')$$,
  'pelo menos um grupo', 'cadastro: exige um grupo');
select pg_temp.erro($$select cmp_solicitar_cadastro('{"tipo":"PJ","documento":"77888999000181","nome":"Tec Sul","email":"a@b.com","telefone":"21999990000","grupos":["Informática e tecnologia"],"regioes":["XX"],"aceite":true}')$$,
  'Estado desconhecido', 'cadastro: estado fora da lista recusado');
insert into ids select 'sol', cmp_solicitar_cadastro('{"tipo":"PJ","documento":"77.888.999/0001-81","nome":"Tec Sul Informática","contato":"Bruna","email":"Bruna@TecSul.com","telefone":"(21) 99999-0000","grupos":["Informática e tecnologia"],"regioes":["RJ","ES"],"aceite":true}') ->> 'protocolo';
select pg_temp.erro($$select cmp_solicitar_cadastro('{"tipo":"PJ","documento":"77888999000181","nome":"Tec Sul","email":"a@b.com","telefone":"21999990000","grupos":["Informática e tecnologia"],"aceite":true}')$$,
  'Já recebemos um pedido', 'cadastro: o mesmo CNPJ com pedido pendente não repete');
select cmp_solicitar_cadastro('{"tipo":"PF","documento":"52998224725","nome":"João Reparos","email":"joao@x.com","telefone":"21988887777","grupos":["Informática e tecnologia"],"aceite":true}');
select pg_temp.erro('select * from cmp_solicitacoes', 'permission', 'anônimo não lê os pedidos de cadastro');
select pg_temp.erro('select * from cmp_assinaturas', 'permission', 'anônimo não lê os acessos');
reset request.headers;
-- comprador abre a requisição para as Oportunidades
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000000d1');
insert into cmp_requisicoes (unidade_id, grupo, titulo, quantidade, valor_estimado, descricao) values (pg_temp.id('itaipu')::uuid, 'Informática e tecnologia', 'Monitor 24 polegadas', 4, 3600, 'Full HD, HDMI');
insert into ids select 'r8', max(id)::text from cmp_requisicoes;
select pg_temp.erro('select cmp_abrir_oportunidade(' || pg_temp.id('r8') || ', current_date + 7)', 'precisa ser: comprador ou gerente', 'solicitante não abre para os fornecedores');
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select pg_temp.erro('select cmp_abrir_oportunidade(' || pg_temp.id('r8') || ', current_date + 7)', 'cidade e o estado', 'só abre com cidade e estado da unidade cadastrados');
reset role;
update cmp_unidades set cidade = 'Niterói', uf = 'RJ' where id = pg_temp.id('itaipu')::uuid;
set role authenticated;
select pg_temp.erro('select cmp_abrir_oportunidade(' || pg_temp.id('r8') || ', current_date + 70)', 'no máximo 60', 'prazo de no máximo 60 dias');
select cmp_abrir_oportunidade(pg_temp.id('r8')::bigint, cmp_hoje() + 7);
select pg_temp.ok((select aberta_fornecedores and status = 'cotacao' and aberta_nome = 'Rafael' from cmp_requisicoes where id = pg_temp.id('r8')::bigint), 'comprador abre a requisição (vai para Em cotação)');
select pg_temp.erro('select cmp_oportunidades_admin()', 'Só a equipe Nervia', 'comprador não vê os pedidos de cadastro');
select pg_temp.ok((select count(*) = 0 from cmp_assinaturas) and (select count(*) = 0 from cmp_solicitacoes), 'comprador não lê acessos nem pedidos');
-- equipe Nervia libera o acesso (pedido da página e fornecedor que já estava na base)
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select pg_temp.ok((select jsonb_array_length(cmp_oportunidades_admin() -> 'solicitacoes') = 2), 'Nervia vê os pedidos de cadastro');
select pg_temp.erro('select cmp_acesso_liberar(' || substr(pg_temp.id('sol'), 3) || ', null, cmp_hoje() - 1, null, null, null, null)', 'hoje ou depois', 'validade no passado recusada');
insert into ids select 'ac', cmp_acesso_liberar(substr(pg_temp.id('sol'), 3)::bigint, null, cmp_hoje() + 30, null, null, 150, 'Pix 22/10') ->> 'codigo';
select pg_temp.ok((select grupos = '{"Informática e tecnologia"}' and email = 'bruna@tecsul.com' and cadastrado_nome <> ''
  from cmp_fornecedores_lista() where documento = '77888999000181'), 'pedido aprovado: fornecedor entra na base com os grupos do pedido');
select pg_temp.erro('select cmp_acesso_liberar(' || substr(pg_temp.id('sol'), 3) || ', null, cmp_hoje() + 30, null, null, null, null)', 'já foi aprovada', 'pedido não é aprovado duas vezes');
insert into ids select 'ac2', cmp_acesso_liberar(null, (select id from cmp_fornecedores_lista() where documento = '77888999000181'), cmp_hoje() + 60, null, '{RJ,ES}', 150, '') ->> 'codigo';
select pg_temp.ok(pg_temp.id('ac2') = pg_temp.id('ac') and (select valido_ate = cmp_hoje() + 60 and renovado_em is not null from cmp_assinaturas where codigo = pg_temp.id('ac')),
  'renovar mantém o mesmo link e muda a validade');
insert into ids select 'acfa', cmp_acesso_liberar(null, pg_temp.id('fa')::uuid, cmp_hoje() + 30, null, '{SP}', null, 'cortesia') ->> 'codigo';
select pg_temp.erro($$select cmp_solicitacao_recusar((select max(id) from cmp_solicitacoes), 'x')$$, 'motivo', 'recusar exige motivo');
select cmp_solicitacao_recusar((select max(id) from cmp_solicitacoes), 'Fora dos grupos atendidos');
-- fornecedor na área de Oportunidades (sem login)
reset request.jwt.claim.sub;
set role anon;
set request.headers = '{"x-forwarded-for":"200.50.60.71","user-agent":"NavegadorForn/2.0"}';
select pg_temp.erro('select cmp_portal_ler(''' || repeat('0', 64) || ''')', 'inválido', 'área de Oportunidades: código errado recusado');
select pg_temp.ok((select x ->> 'situacao' = 'ativo' and jsonb_array_length(x -> 'oportunidades') = 1 and x -> 'oportunidades' -> 0 ->> 'cidade' = 'Niterói'
  and x -> 'oportunidades' -> 0 ->> 'titulo' = 'Monitor 24 polegadas' and not (x -> 'oportunidades' -> 0) ? 'valor_estimado'
  and x::text not like '%Multicenter%' and x::text not like '%Carla%' from cmp_portal_ler(pg_temp.id('ac')) x),
  'fornecedor vê a oportunidade do seu grupo e estado, sem o nome da empresa, quem pediu ou valor estimado');
select pg_temp.ok((select jsonb_array_length(cmp_portal_ler(pg_temp.id('acfa')) -> 'oportunidades') = 0), 'fornecedor que só entrega em SP não vê a oportunidade do RJ');
insert into ids select 'cp', cmp_portal_participar(pg_temp.id('ac'), pg_temp.id('r8')::bigint) ->> 'codigo';
select pg_temp.ok((cmp_portal_participar(pg_temp.id('ac'), pg_temp.id('r8')::bigint) ->> 'codigo') = pg_temp.id('cp'), 'participar de novo devolve o mesmo convite');
select pg_temp.erro('select cmp_portal_participar(''' || pg_temp.id('acfa') || ''', ' || pg_temp.id('r8') || ')', 'não está mais aberta', 'não participa de oportunidade fora dos seus estados');
select pg_temp.ok((select x ->> 'unidade' = 'Empresa compradora em Niterói/RJ' and x ->> 'origem' = 'portal' and x::text not like '%Multicenter%'
  from cmp_cotacao_ler(pg_temp.id('cp')) x), 'página de cotação de quem veio pelas Oportunidades não mostra o nome da empresa');
select pg_temp.ok((cmp_cotacao_enviar(pg_temp.id('cp'), '{"preco_unitario":"890","prazo_dias":"5","pagamento":"À vista","declarante":"Bruna","aceite":true}') ->> 'protocolo') like 'P-%',
  'fornecedor das Oportunidades envia a proposta pela mesma página de cotação');
reset request.headers;
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000000d2');
select pg_temp.ok((select c.origem = 'portal' and c.prazo = r.aberta_ate and c.respondido_em is not null from cmp_convites c join cmp_requisicoes r on r.id = c.requisicao_id where c.codigo = pg_temp.id('cp'))
  and (select count(*) = 1 from cmp_propostas where requisicao_id = pg_temp.id('r8')::bigint and origem = 'fornecedor'),
  'comprador vê o convite das Oportunidades e a proposta no mapa');
select cmp_abrir_oportunidade(pg_temp.id('r8')::bigint, cmp_hoje() + 10);
select pg_temp.ok((select prazo = cmp_hoje() + 10 from cmp_convites where codigo = pg_temp.id('cp')), 'mudar o prazo leva junto o convite de quem entrou pelas Oportunidades');
select cmp_fechar_oportunidade(pg_temp.id('r8')::bigint);
reset role;
set role anon;
select pg_temp.ok((select jsonb_array_length(cmp_portal_ler(pg_temp.id('ac')) -> 'oportunidades') = 0), 'requisição fechada some das Oportunidades');
reset role;
update cmp_requisicoes set aberta_fornecedores = true where id = pg_temp.id('r8')::bigint;
update cmp_assinaturas set valido_ate = cmp_hoje() - 1 where codigo = pg_temp.id('ac');
set role anon;
select pg_temp.ok((select x ->> 'situacao' = 'vencido' and jsonb_array_length(x -> 'oportunidades') = 0 from cmp_portal_ler(pg_temp.id('ac')) x), 'acesso vencido não mostra oportunidades');
select pg_temp.erro('select cmp_portal_participar(''' || pg_temp.id('ac') || ''', ' || pg_temp.id('r8') || ')', 'venceu', 'acesso vencido não participa');
reset role;
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select cmp_acesso_revogar((select id from cmp_assinaturas where codigo = pg_temp.id('acfa')), 'Pediu para sair');
reset role;
set role anon;
select pg_temp.ok((cmp_portal_ler(pg_temp.id('acfa')) ->> 'situacao') = 'cancelado', 'acesso cancelado pela Nervia');
reset role;
select pg_temp.ok((select regioes = '{ES,RJ}' from cmp_fornecedores where documento = '77888999000181') and (select regioes = '{SP}' from cmp_fornecedores where id = pg_temp.id('fa')::uuid),
  'estados do fornecedor gravados (pedido e liberação)');
select pg_temp.ok(exists (select 1 from auditoria where acao = 'compras_cadastro_solicitado' and ip = '200.50.60.70' and navegador = 'NavegadorForn/2.0')
  and exists (select 1 from auditoria where acao = 'compras_acesso_liberado') and exists (select 1 from auditoria where acao = 'compras_acesso_renovado')
  and exists (select 1 from auditoria where acao = 'compras_acesso_cancelado') and exists (select 1 from auditoria where acao = 'compras_cadastro_recusado')
  and exists (select 1 from auditoria where acao = 'compras_oportunidade_aberta') and exists (select 1 from auditoria where acao = 'compras_oportunidade_fechada')
  and exists (select 1 from auditoria where acao = 'compras_oportunidade_participacao' and ip = '200.50.60.71'),
  'Oportunidades: pedido, liberação, renovação, cancelamento, recusa, abrir, fechar e participação na auditoria');
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- Contas e Licenças Microsoft 365 (lic_)
select pg_temp.ok((select count(*) = 7 from lic_unidades) and (select count(*) = 1 from apps where id = 'licencas' and manual_url like '/apps/licencas/ajuda/%'),
  'licenças: 7 unidades iniciais e app cadastrado com cartão e manual');
insert into lic_acessos select '00000000-0000-0000-0000-00000000000b', id from lic_unidades where dominio = 'vogue';
create temp table lic_ids (k text primary key, v text); grant all on lic_ids to authenticated;
insert into lic_ids select dominio, id::text from lic_unidades where dominio in ('vogue', 'parksul');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2($$select lic_carregar(current_date, 'x.csv', 1, '[{"unidade_id":"$$ || (select v from lic_ids where k = 'vogue') || $$","login":"a@vogue.com.br"}]')$$,
  'Só a equipe Nervia', 'cliente não carrega exportação');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select lic_carregar('2026-09-01', 'users_01_09_2026.csv', 50, jsonb_build_array(
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'vogue'), 'login', 'Ana@vogue.com.br', 'nome', 'Ana', 'licencas', '{"Microsoft 365 Business Standard"}'),
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'vogue'), 'login', 'bia@vogue.com.br', 'nome', 'Bia', 'bloqueada', true, 'licencas', '{"Exchange Online (Plan 1)"}'),
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'parksul'), 'login', 'caio@parksul.com.br', 'nome', 'Caio', 'licencas', '{}')));
select pg_temp.ok((select contas = 3 and linhas_arquivo = 50 and carregado_nome <> '' from lic_cargas where exportado_em = '2026-09-01')
  and (select login = 'ana@vogue.com.br' from lic_contas where nome = 'Ana'), 'admin carrega a exportação (login em minúsculas)');
select pg_temp.erro2($$select lic_carregar('2026-09-01', 'x.csv', 1, '[{"unidade_id":"$$ || (select v from lic_ids where k = 'vogue') || $$","login":"z@vogue.com.br"}]')$$,
  'Já existe uma carga de 01/09/2026', 'mesma data não substitui sem marcar');
select pg_temp.erro2($$select lic_carregar('2026-09-02', 'x.csv', 1, '[{"unidade_id":"$$ || (select v from lic_ids where k = 'vogue') || $$","login":"x#EXT#@vogue.com.br"}]')$$,
  'convidado', 'conta de convidado recusada');
select pg_temp.erro2($$select lic_carregar('2026-09-02', 'x.csv', 1, '[]')$$, 'Nenhuma conta', 'arquivo sem contas das unidades recusado');
-- outro tenant (outros domínios) na mesma data: não conflita nem apaga as unidades do primeiro arquivo
insert into lic_unidades (nome, dominio, ordem) values ('Outra Empresa', 'outraempresa', 90);
insert into lic_ids select 'outra', id::text from lic_unidades where dominio = 'outraempresa';
select lic_carregar('2026-09-01', 'outro_tenant.csv', 9, jsonb_build_array(
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'outra'), 'login', 'gil@outraempresa.com.br', 'nome', 'Gil', 'licencas', '{"Power BI Pro"}')));
select pg_temp.ok((select count(*) = 2 from lic_cargas where exportado_em = '2026-09-01') and (select count(*) = 4 from lic_contas)
  and (select unidades = array[(select v from lic_ids where k = 'outra')::uuid] from lic_cargas where arquivo = 'outro_tenant.csv'),
  'arquivo de outro tenant na mesma data entra sem "já existe" e sem apagar as outras unidades');
select pg_temp.erro2($$select lic_carregar('2026-09-01', 'x.csv', 1, '[{"unidade_id":"$$ || (select v from lic_ids where k = 'parksul') || $$","login":"z@parksul.com.br"}]')$$,
  'Já existe uma carga de 01/09/2026 para: Shopping Park Sul.', '"já existe" cita só a unidade repetida');
select lic_carregar('2026-09-01', 'so_parksul.csv', 1, jsonb_build_array(
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'parksul'), 'login', 'davi@parksul.com.br', 'nome', 'Davi')), true);
select pg_temp.ok((select count(*) = 2 from lic_contas c join lic_cargas k on k.id = c.carga_id where k.arquivo = 'users_01_09_2026.csv')
  and (select contas = 2 and unidades = array[(select v from lic_ids where k = 'vogue')::uuid] from lic_cargas where arquivo = 'users_01_09_2026.csv')
  and (select count(*) = 0 from lic_contas where login = 'caio@parksul.com.br') and (select count(*) = 1 from lic_contas where login = 'davi@parksul.com.br')
  and (select count(*) = 1 from lic_contas where login = 'gil@outraempresa.com.br'),
  'substituir troca só a unidade do arquivo novo (Vogue e a outra empresa ficam)');
select lic_carregar('2026-09-01', 'so_outra.csv', 1, jsonb_build_array(
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'outra'), 'login', 'gil@outraempresa.com.br', 'nome', 'Gil')), true);
select pg_temp.ok((select count(*) = 0 from lic_cargas where arquivo = 'outro_tenant.csv') and (select count(*) = 3 from lic_cargas),
  'carga que fica sem nenhuma unidade é apagada');
select lic_salvar_fatura('2026-09-01', jsonb_build_array(
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'outra'), 'produto', 'Power BI Pro', 'quantidade', 1, 'valor_unitario', 96.4)));
select lic_salvar_fatura('2026-09-15', jsonb_build_array(
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'vogue'), 'produto', 'Microsoft 365 Business Standard', 'quantidade', 3, 'valor_unitario', 70.5),
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'vogue'), 'produto', 'Microsoft 365 Business Standard', 'quantidade', 1, 'valor_unitario', 70.5)));
select pg_temp.ok((select quantidade = 4 and mes = '2026-09-01' from lic_faturas where unidade_id = (select v from lic_ids where k = 'vogue')::uuid) and (select count(*) = 2 from lic_faturas), 'fatura do mês: linhas do mesmo produto somadas, mês normalizado');
select pg_temp.erro2($$select lic_salvar_fatura('2026-09-01', '[{"unidade_id":"$$ || (select v from lic_ids where k = 'vogue') || $$","produto":"x","quantidade":1}]')$$,
  'Já existe fatura de 09/2026 para: Vogue (1 itens)', 'fatura do mesmo mês não substitui sem marcar (cita só a unidade repetida)');
select pg_temp.ok((select count(*) >= 3 from auditoria where acao in ('licencas_carga', 'licencas_fatura', 'licencas_acesso_liberado')), 'carga, fatura e acesso auditados');
-- cliente vê só a unidade liberada
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 2 from lic_contas) and (select count(*) = 1 from lic_unidades) and (select count(*) = 1 from lic_faturas)
  and (select count(*) = 1 from lic_cargas), 'cliente vê só as contas, a unidade e a fatura liberadas');
select pg_temp.erro2('insert into lic_contas (carga_id, unidade_id, login) select id, (select v from lic_ids where k = ''vogue'')::uuid, ''hack@vogue.com.br'' from lic_cargas',
  'permission', 'cliente não grava conta direto');
select pg_temp.erro2('select lic_excluir_carga((select id from lic_cargas))', 'Só a equipe Nervia', 'cliente não exclui carga');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from lic_contas) and (select count(*) = 0 from lic_cargas), 'login sem acesso não vê nada');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select lic_excluir_carga((select id from lic_cargas where arquivo = 'so_parksul.csv'));
select pg_temp.ok((select count(*) = 0 from lic_contas where unidade_id = (select v from lic_ids where k = 'parksul')::uuid) and (select count(*) = 3 from lic_contas), 'excluir a carga apaga só as contas dela');
select lic_excluir_carga(id) from lic_cargas;
select pg_temp.ok((select count(*) = 0 from lic_contas), 'excluir as cargas apaga as contas');
reset role;
reset request.jwt.claim.sub;
-- formulário da fatura pelo link
grant all on lic_ids to anon;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2($$select lic_pedido_criar(current_date, current_date + 5, array['$$ || (select v from lic_ids where k = 'vogue') || $$']::uuid[], 'x', '', '')$$, 'Só a equipe Nervia', 'cliente não gera link');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select lic_salvar_fatura('2026-09-01', jsonb_build_array(jsonb_build_object('unidade_id', (select v from lic_ids where k = 'vogue'), 'produto', 'Power BI Pro', 'quantidade', 2, 'valor_unitario', 96.4)), true);
insert into lic_ids select 'cod', lic_pedido_criar('2026-10-20', current_date + 5, array[(select v from lic_ids where k = 'vogue')::uuid], 'Fulana', '21999990000', '') ->> 'codigo';
reset role;
set role anon;
select pg_temp.erro2('select * from lic_pedidos', 'permission', 'anônimo não lê os pedidos');
select pg_temp.erro2($$select lic_formulario_ler('$$ || repeat('0', 64) || $$')$$, 'Link inválido', 'código errado recusado');
select pg_temp.ok((select (d ->> 'situacao') = 'aberto' and (d ->> 'mes') = '2026-10-01' and jsonb_array_length(d -> 'unidades') = 1
  and (d -> 'anterior' -> 0 ->> 'produto') = 'Power BI Pro' and d -> 'resposta' = 'null'::jsonb
  from (select lic_formulario_ler((select v from lic_ids where k = 'cod')) d) x), 'link mostra mês, unidade e a fatura anterior para conferir');
select pg_temp.erro2($$select lic_formulario_enviar('$$ || (select v from lic_ids where k = 'cod') || $$', '{"declarante":"Fulana","aceite":true,"itens":[{"unidade_id":"$$ || (select v from lic_ids where k = 'parksul') || $$","produto":"Power BI Pro","quantidade":1,"valor_unitario":1}]}')$$,
  'Unidade fora deste formulário', 'não envia para unidade fora do link');
select pg_temp.erro2($$select lic_formulario_enviar('$$ || (select v from lic_ids where k = 'cod') || $$', '{"declarante":"Fulana","itens":[]}')$$, 'declaração', 'exige a declaração');
select lic_formulario_enviar((select v from lic_ids where k = 'cod'), jsonb_build_object('declarante', 'Fulana de Tal', 'aceite', true, 'itens', jsonb_build_array(
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'vogue'), 'produto', 'Power BI Pro', 'quantidade', '3', 'valor_unitario', '96.40'))));
select lic_formulario_enviar((select v from lic_ids where k = 'cod'), jsonb_build_object('declarante', 'Fulana de Tal', 'aceite', true, 'itens', jsonb_build_array(
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'vogue'), 'produto', 'Power BI Pro', 'quantidade', 4, 'valor_unitario', 96.4),
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'vogue'), 'produto', 'Copilot', 'quantidade', 1, 'valor_unitario', 150))));
reset role;
select pg_temp.ok((select string_agg(status, ',' order by id) = 'substituida,pendente' from lic_respostas)
  and (select (itens -> 1 ->> 'fora_da_lista')::boolean from lic_respostas where status = 'pendente')
  and (select count(*) = 2 from auditoria where acao = 'licencas_link_respondido' and papel = 'sistema' and nome = 'Fulana de Tal (pelo link)')
  and (select count(*) = 1 from auditoria where acao = 'licencas_link_aberto'),
  'reenvio substitui a pendente; licença fora da lista marcada; abertura e envio auditados');
select pg_temp.ok((select count(*) = 0 from lic_faturas where mes = '2026-10-01'), 'resposta pendente ainda não é fatura');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 0 from lic_respostas), 'cliente com login não vê as respostas');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
-- fatura de outubro já carregada para Vogue (link) e Park Sul (fora do link)
select lic_salvar_fatura('2026-10-01', jsonb_build_array(
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'vogue'), 'produto', 'Power BI Pro', 'quantidade', 9, 'valor_unitario', 1),
  jsonb_build_object('unidade_id', (select v from lic_ids where k = 'parksul'), 'produto', 'Microsoft 365 Business Basic', 'quantidade', 7, 'valor_unitario', 30.78)));
select pg_temp.erro2($$select lic_resposta_aprovar((select id from lic_respostas where status = 'pendente'))$$,
  'Já existe fatura de 10/2026 para estas unidades (1 itens)', 'aprovar não substitui sem marcar');
select lic_resposta_aprovar((select id from lic_respostas where status = 'pendente'), true);
select pg_temp.ok((select count(*) = 2 and sum(quantidade) = 5 from lic_faturas where mes = '2026-10-01' and unidade_id = (select v from lic_ids where k = 'vogue')::uuid)
  and (select status = 'aprovada' and decidido_nome <> '' from lic_respostas order by id desc limit 1), 'Nervia aprova e a resposta vira a fatura do mês');
select pg_temp.ok((select count(*) = 1 and sum(quantidade) = 7 from lic_faturas where mes = '2026-10-01' and unidade_id = (select v from lic_ids where k = 'parksul')::uuid)
  and exists (select 1 from auditoria where acao = 'licencas_fatura' and detalhes ->> 'origem' like 'formulário F-%'),
  'substituir pelo formulário troca só as unidades do link (Park Sul fica)');
select pg_temp.erro2('select lic_resposta_aprovar((select max(id) from lic_respostas))', 'já foi aprovada', 'não aprova duas vezes');
select lic_pedido_cancelar((select max(id) from lic_pedidos));
reset role;
set role anon;
select pg_temp.erro2($$select lic_formulario_enviar('$$ || (select v from lic_ids where k = 'cod') || $$', '{"declarante":"Fulana","aceite":true,"itens":[{"unidade_id":"x","produto":"Power BI Pro","quantidade":1,"valor_unitario":1}]}')$$,
  'cancelado', 'link cancelado não recebe mais');
reset role;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- vitrine da Área do Cliente
select pg_temp.ok((select string_agg(id || '=' || situacao, ',' order by id) from apps where id in ('compras', 'monitor', 'notas', 'produtos', 'telefonia'))
  = 'compras=disponivel,monitor=oculto,notas=disponivel,produtos=em_breve,telefonia=disponivel', 'situação inicial dos apps');
select pg_temp.ok((select not ativo and demo_url = '/demo/produtos/' from apps where id = 'produtos'), 'Controle de Produtos em breve, inativo, com demo');
update apps set situacao = 'em_desenvolvimento', demo_url = '/segredo/' where id = 'velho';
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select string_agg(id, ',' order by id) from apps_vitrine()) = 'compras,contratos,midia,painel-nf,produtos,site-negocios,studio,telefonia,velho',
  'vitrine: apps fora da grade do login, sem oculto');
select pg_temp.ok((select demo_url = '' from apps_vitrine() where id = 'velho') and (select demo_url = '/demo/compras/' from apps_vitrine() where id = 'compras'),
  'em desenvolvimento não mostra link de demonstração');
select pg_temp.ok((select count(*) = 0 from apps where id = 'produtos'), 'cliente não lê o app da vitrine pela tabela');
select app_reagir('compras', 'curti');
select app_reagir('compras', 'nao_curti', '  faltou integração com o ERP  ');
select pg_temp.ok((select count(*) = 1 and min(reacao) = 'nao_curti' and min(comentario) = 'faltou integração com o ERP' from app_reacoes), 'uma reação por app; trocar mantém uma linha');
select pg_temp.ok((select reacao = 'nao_curti' and comentario <> '' from apps_vitrine() where id = 'compras'), 'vitrine devolve a minha reação');
select app_reagir('compras', 'interesse', 'ignorado');
select pg_temp.ok((select reacao = 'interesse' and comentario = '' from app_reacoes where app_id = 'compras'), 'comentário só no "não curti"');
select app_reagir('produtos', 'curti');
select app_reagir('velho', 'curti');
select app_reagir('velho', '');
select pg_temp.ok((select count(*) = 0 from app_reacoes where app_id = 'velho'), 'reação retirada');
select pg_temp.erro2('select app_reagir(''notas'', ''curti'')', 'não está na vitrine', 'não reage a app que já tem');
select pg_temp.erro2('select app_reagir(''monitor'', ''curti'')', 'não está na vitrine', 'não reage a app oculto');
select pg_temp.erro2('select app_reagir(''compras'', ''amei'')', 'Reação inválida', 'reação fora da lista');
select pg_temp.erro2('insert into app_reacoes (user_id, app_id, reacao) values (''00000000-0000-0000-0000-00000000000b'', ''telefonia'', ''curti'')', 'permission', 'cliente não grava reação direto');
select app_registrar_clique('compras', 'demo');
select app_registrar_clique('compras', 'demo');
select app_registrar_clique('compras', 'quero_conhecer');
select pg_temp.erro2('select app_registrar_clique(''monitor'', ''demo'')', 'não está na vitrine', 'clique em app oculto recusado');
select pg_temp.ok((select count(*) = 0 from app_cliques), 'cliente não lê os cliques');
select pg_temp.erro2('select * from apps_interesse()', 'Só a equipe Nervia', 'cliente não vê o interesse');
update perfis set empresa = 'Eu mesmo' where user_id = '00000000-0000-0000-0000-00000000000b';
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from app_reacoes), 'outro login não vê a reação dos outros');
select pg_temp.ok((select reacao is null from apps_vitrine() where id = 'compras'), 'vitrine do outro login sem reação');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.ok((select string_agg(id, ',' order by id) from apps_vitrine()) = 'produtos,site-negocios,velho', 'admin: vitrine só com o que não está ativo');
select pg_temp.ok((select count(*) = 2 from app_reacoes) and (select count(*) = 2 from app_cliques), 'admin lê reações e cliques (clique repetido em 1 min conta uma vez)');
select pg_temp.ok((select empresa <> 'Eu mesmo' and empresa <> '' and cliques_demo = 1 and cliques_conhecer = 1 and reacao = 'interesse'
  from apps_interesse() where app_id = 'compras'), 'interesse: empresa pelos acessos do login, cliques e reação');
update perfis set empresa = 'Linum Comércio' where user_id = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select empresa = 'Linum Comércio' from apps_interesse() where app_id = 'compras'), 'admin preenche a empresa do login');
-- ---------------------------------------------------------------- Sistema Linum: Estoque (lin_)
reset role;
select pg_temp.ok((select count(*) = 2 from lin_lojas) and (select situacao = 'oculto' and manual_url like '/apps/linum/ajuda/%' from apps where id = 'linum'),
  'linum: lojas Gávea e Ipanema e app cadastrado fora da vitrine');
insert into lin_produtos (id, referencia, descricao, categoria, preco_custo, preco_venda) values
  ('10000000-0000-0000-0000-000000000001', 'VES01', 'Vestido Mar', 'Vestido', 150, 489),
  ('10000000-0000-0000-0000-000000000002', 'CAL01', 'Calça Areia', 'Calça', 90, 359);
insert into lin_produtos (id, referencia, descricao, ativo) values ('10000000-0000-0000-0000-000000000003', 'OLD01', 'Peça antiga', false);
insert into lin_variantes (id, produto_id, cor, tamanho, preco_custo) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'Azul', 'P', 150),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001', 'Azul', 'M', 150),
  ('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000002', 'Cru', 'G', 90),
  ('20000000-0000-0000-0000-000000000004', '10000000-0000-0000-0000-000000000003', 'Preto', 'U', 10);
insert into lin_variantes (id, produto_id, cor, tamanho, ativo) values ('20000000-0000-0000-0000-000000000005', '10000000-0000-0000-0000-000000000002', 'Cru', 'P', false);
create temp table lin_ids (k text primary key, v uuid); grant all on lin_ids to authenticated, anon;
insert into lin_ids select case nome when 'Gávea' then 'gav' else 'ipa' end, id from lin_lojas;
-- b = dono da Linum, c = vendedora; o papel só vale com o app liberado
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2('select lin_estoque_ler()', 'não tem acesso ao Sistema Linum', 'linum: login sem papel não lê o estoque');
select pg_temp.erro2($$select lin_membro_salvar('00000000-0000-0000-0000-00000000000b', 'dono')$$, 'Somente a equipe Nervia', 'linum: cliente não define papel');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.erro2($$select lin_membro_salvar('00000000-0000-0000-0000-00000000000b', 'dono')$$, 'Libere o app', 'linum: papel exige o app liberado');
reset role;
insert into app_acessos values ('00000000-0000-0000-0000-00000000000b', 'linum'), ('00000000-0000-0000-0000-00000000000c', 'linum');
set role authenticated;
select lin_membro_salvar('00000000-0000-0000-0000-00000000000b', 'dono');
select lin_membro_salvar('00000000-0000-0000-0000-00000000000c', 'vendedora', (select v from lin_ids where k = 'ipa'));
select pg_temp.ok((select count(*) = 2 from jsonb_array_elements(lin_equipe()) e where e->>'papel' is not null), 'linum: equipe lista os logins com papel');
select pg_temp.ok((select count(*) = 2 from auditoria where acao = 'linum_papel_definido'), 'linum: papel definido vai para a auditoria');
-- dono movimenta
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok(lin_movimentar('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), 'entrada', 5, '2026-10-20', 'chegada') = 5, 'linum: entrada soma');
select lin_movimentar('20000000-0000-0000-0000-000000000003', (select v from lin_ids where k = 'gav'), 'entrada', 2);
select pg_temp.ok(lin_movimentar('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), 'saida', 1, null, 'perda') = 4, 'linum: saída baixa');
select pg_temp.erro2($$select lin_movimentar('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), 'saida', 9)$$,
  'Estoque insuficiente: a loja tem 4', 'linum: saída maior que o estoque recusada');
select pg_temp.erro2($$select lin_movimentar('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), 'entrada', 0)$$,
  'maior que zero', 'linum: quantidade zero recusada');
select pg_temp.erro2($$select lin_movimentar('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), 'venda', 1)$$,
  'Tipo inválido', 'linum: venda não entra pela movimentação manual');
select pg_temp.erro2($$select lin_transferir('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), (select v from lin_ids where k = 'ipa'), 3)$$, 'permission denied', 'linum 2.33: transferência direta (sem aceite) fora da tela');
reset role;   -- a função continua existindo (dados antigos); testada fora da tela
select lin_transferir('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), (select v from lin_ids where k = 'ipa'), 3, '2026-10-21', 'vitrine');
set role authenticated;
select pg_temp.ok((select quantidade = 1 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000001' and loja_id = (select v from lin_ids where k = 'gav'))
  and (select quantidade = 3 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000001' and loja_id = (select v from lin_ids where k = 'ipa')),
  'linum: transferência tira da origem e põe no destino');
reset role;
select pg_temp.erro2($$select lin_transferir('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), (select v from lin_ids where k = 'ipa'), 2)$$,
  'insuficiente na loja de origem', 'linum: transferência maior que a origem recusada');
select pg_temp.erro2($$select lin_transferir('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), (select v from lin_ids where k = 'gav'), 1)$$,
  'diferentes', 'linum: transferência para a mesma loja recusada');
set role authenticated;
select lin_ajustar('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'ipa'), 7);
select lin_ajustar('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'ipa'), 0, null, 'contagem');
select pg_temp.erro2($$select lin_ajustar('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'ipa'), 0)$$, 'nada a ajustar', 'linum: ajuste para a mesma quantidade recusado');
select pg_temp.erro2($$select lin_ajustar('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'ipa'), -1)$$, 'negativa', 'linum: ajuste negativo recusado');
select pg_temp.ok((select antes = 0 and depois = 7 and quantidade = 7 and observacao = 'Ajuste de 0 para 7' from lin_movimentos where tipo = 'ajuste' order by id limit 1)
  and (select antes = 7 and depois = 0 and observacao = 'contagem' from lin_movimentos where tipo = 'ajuste' order by id desc limit 1),
  'linum: ajuste guarda antes/depois e observação automática');
select pg_temp.ok((select count(*) = 6 from lin_movimentos) and (select bool_and(criado_por = '00000000-0000-0000-0000-00000000000b' and criado_nome <> '') from lin_movimentos)
  and (select data = '2026-10-21' and loja_destino_id is not null from lin_movimentos where tipo = 'transferencia'),
  'linum: cada movimentação no histórico com quem e quando');
reset role;   -- pela tela o RLS já não deixa; o gatilho segura até o dono do banco
select pg_temp.erro2('update lin_movimentos set quantidade = 99', 'não pode ser alterado', 'linum: histórico não se altera (nem fora da tela)');
set role authenticated;
select pg_temp.erro2($$insert into lin_estoque values ('20000000-0000-0000-0000-000000000003', (select v from lin_ids where k = 'ipa'), 50)$$, 'row-level security', 'linum: estoque não se grava direto');
select pg_temp.ok((select count(*) = 3 from lin_produtos) and (select sum(preco_custo) = 240 from lin_produtos), 'linum: dono lê o catálogo com custo');
select pg_temp.ok((select e->>'papel' = 'dono' and jsonb_array_length(e->'lojas') = 2 and jsonb_array_length(e->'produtos') = 2
    and (select jsonb_array_length(p->'variantes') from jsonb_array_elements(e->'produtos') p where p->>'referencia' = 'CAL01') = 1
    and jsonb_array_length(e->'estoque') = 3 from (select lin_estoque_ler() e) x),
  'linum: leitura traz só produtos e variações ativos e as quantidades diferentes de zero');
-- vendedora: só consulta, sem custo
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select e->>'papel' = 'vendedora' and jsonb_array_length(e->'produtos') = 2 and position('custo' in e::text) = 0 from (select lin_estoque_ler() e) x),
  'linum: vendedora consulta o estoque sem preço de custo');
select pg_temp.ok((select bool_and(p ? 'tecido' and p ? 'codigo_barras') from jsonb_array_elements((select lin_estoque_ler())->'produtos') p),
  'linum: a vendedora recebe tecido e código de barras para as etiquetas');
select pg_temp.ok((select count(*) = 0 from lin_produtos) and (select count(*) = 0 from lin_variantes) and (select count(*) = 0 from lin_movimentos)
  and (select count(*) = 0 from lin_estoque) and (select count(*) = 2 from lin_lojas), 'linum: vendedora não lê tabelas com custo nem o histórico');
select pg_temp.erro2($$select lin_movimentar('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), 'entrada', 1)$$, 'Somente o Dono', 'linum: vendedora não movimenta');
select pg_temp.erro2($$select lin_ajustar('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), 1)$$, 'Somente o Dono', 'linum: vendedora não ajusta');
select pg_temp.erro2($$select lin_transferir('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'ipa'), (select v from lin_ids where k = 'gav'), 1)$$, 'permission denied', 'linum: vendedora não transfere direto');
-- app retirado na Área do Cliente: o papel deixa de valer
reset role;
delete from app_acessos where user_id = '00000000-0000-0000-0000-00000000000c' and app_id = 'linum';
set role authenticated;
select pg_temp.erro2('select lin_estoque_ler()', 'não tem acesso', 'linum: sem o app liberado o papel não vale');
set role anon;
select pg_temp.erro2('select lin_estoque_ler()', 'permission', 'linum: anônimo não lê o estoque');
reset role;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select lin_membro_salvar('00000000-0000-0000-0000-00000000000b', '');
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'linum_papel_retirado'), 'linum: papel retirado auditado');
-- Sistema Linum: Produtos
reset role;
insert into lin_codigos values (extract(year from now() at time zone 'America/Sao_Paulo')::int, 235)
  on conflict (ano) do update set ultimo = 235;   -- continua a numeração do sistema antigo
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select lin_membro_salvar('00000000-0000-0000-0000-00000000000b', 'dono');
reset role; insert into app_acessos values ('00000000-0000-0000-0000-00000000000c', 'linum'); set role authenticated;
select lin_membro_salvar('00000000-0000-0000-0000-00000000000c', 'vendedora', (select v from lin_ids where k = 'gav'));
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
create temp table lin_p (k text primary key, v uuid); reset role; grant all on lin_p to authenticated; set role authenticated;
insert into lin_p values ('saia', lin_produto_salvar('{"referencia":"SAI01","descricao":"Saia Duna","categoria":"Saia","fornecedor":"Ateliê X","preco_custo":"80.5","preco_venda":"299.9"}'));
select pg_temp.ok((select codigo_barras = extract(year from now() at time zone 'America/Sao_Paulo')::int || '0000236' and preco_venda = 299.9 and ativo
  from lin_produtos where id = (select v from lin_p where k = 'saia')), 'linum produtos: código de barras automático continua a numeração (ano + 7 dígitos)');
select pg_temp.erro2($$select lin_produto_salvar('{"referencia":"sai01","descricao":"Outra"}')$$, 'Já existe um produto com a referência', 'linum produtos: referência repetida recusada (maiúsculas/minúsculas)');
select pg_temp.erro2($$select lin_produto_salvar('{"referencia":"X1","descricao":" "}')$$, 'Informe a descrição', 'linum produtos: descrição obrigatória');
select pg_temp.erro2($$select lin_produto_salvar('{"referencia":"X1","descricao":"X","preco_venda":"-1"}')$$, 'não pode ser negativo', 'linum produtos: preço negativo recusado');
select lin_produto_salvar(jsonb_build_object('id', (select v from lin_p where k = 'saia'), 'referencia', 'SAI01', 'descricao', 'Saia Duna Longa', 'preco_venda', '319', 'ativo', true));
select lin_produto_salvar(jsonb_build_object('id', (select v from lin_p where k = 'saia'), 'referencia', 'SAI01', 'descricao', 'Saia Duna Longa', 'preco_venda', '319', 'ativo', true));   -- salvo de novo sem mudança
select pg_temp.ok((select descricao = 'Saia Duna Longa' and preco_venda = 319 and preco_custo is null and codigo_barras like '%0000236' from lin_produtos where id = (select v from lin_p where k = 'saia')),
  'linum produtos: edição salva e o código de barras não muda');
reset role;
update lin_produtos set codigo_barras = 'X' where referencia = 'SAI01';
select pg_temp.ok((select codigo_barras like '%0000236' from lin_produtos where referencia = 'SAI01'), 'linum produtos: código de barras não muda nem por fora da tela');
set role authenticated;
select pg_temp.ok(lin_variantes_criar((select v from lin_p where k = 'saia'), '{Areia, Preto,Areia}', '{P,M}') = 4
  and lin_variantes_criar((select v from lin_p where k = 'saia'), '{Areia,Verde}', '{M}') = 1, 'linum produtos: cores × tamanhos criam só as variações que faltam');
select pg_temp.ok((select count(*) = 5 and bool_and(codigo_barras is null) from lin_variantes where produto_id = (select v from lin_p where k = 'saia')),
  'linum produtos: variação comum usa o código do produto');
select pg_temp.erro2($$select lin_variantes_criar((select v from lin_p where k = 'saia'), '{}', '{P}')$$, 'ao menos uma cor', 'linum produtos: sem cor recusado');
insert into lin_p values ('esp', lin_variante_salvar(jsonb_build_object('produto_id', (select v from lin_p where k = 'saia'), 'cor', 'Areia', 'tamanho', 'M', 'edicao', 'Bordada', 'preco_venda', '450')));
select pg_temp.ok((select edicao = 'Bordada' and preco_venda = 450 and codigo_barras like '%0000237' from lin_variantes where id = (select v from lin_p where k = 'esp')),
  'linum produtos: peça especial com preço e código de barras próprios');
select pg_temp.erro2($$select lin_variante_salvar(jsonb_build_object('produto_id', (select v from lin_p where k = 'saia'), 'cor', 'Areia', 'tamanho', 'M', 'edicao', 'Bordada'))$$,
  'Já existe Areia M Bordada', 'linum produtos: peça especial repetida recusada');
select pg_temp.erro2($$select lin_variante_salvar(jsonb_build_object('produto_id', (select v from lin_p where k = 'saia'), 'cor', 'Areia', 'tamanho', 'M'))$$,
  'Informe a edição', 'linum produtos: peça especial nova exige edição');
select lin_variante_salvar(jsonb_build_object('id', (select id from lin_variantes where produto_id = (select v from lin_p where k = 'saia') and cor = 'Preto' and tamanho = 'P'),
  'edicao', 'Pintada', 'preco_venda', '', 'preco_custo', '95'));
select pg_temp.ok((select edicao = 'Pintada' and preco_venda is null and preco_custo = 95 and codigo_barras like '%0000238' from lin_variantes where cor = 'Preto' and tamanho = 'P'),
  'linum produtos: variação que vira peça especial ganha código próprio');
-- 2.11: corrigir cor e tamanho (a peça especial com estoque continua com o histórico)
select lin_movimentar((select v from lin_p where k = 'esp'), (select v from lin_ids where k = 'gav'), 'entrada', 2);
select lin_variante_salvar(jsonb_build_object('id', (select v from lin_p where k = 'esp'), 'cor', 'Areia Clara', 'tamanho', 'G', 'edicao', 'Bordada', 'preco_venda', '450'));
select pg_temp.ok((select cor = 'Areia Clara' and tamanho = 'G' and codigo_barras like '%0000237' from lin_variantes where id = (select v from lin_p where k = 'esp')::uuid)
  and (select quantidade = 2 from lin_estoque where variante_id = (select v from lin_p where k = 'esp')::uuid),
  'linum 2.11: cor e tamanho corrigidos, mesmo código de barras e estoque');
select pg_temp.erro2($$select lin_variante_salvar(jsonb_build_object('id', (select v from lin_p where k = 'esp'), 'tamanho', 'P, M', 'edicao', 'Bordada'))$$, 'sem vírgula', 'linum 2.11: tamanho com vírgula recusado');
select pg_temp.erro2($$select lin_variante_salvar(jsonb_build_object('id', (select v from lin_p where k = 'esp'), 'cor', 'Preto', 'tamanho', 'P', 'edicao', 'Pintada'))$$, 'Já existe Preto P Pintada', 'linum 2.11: não vira outra variação que já existe');
select pg_temp.erro2($$select lin_variante_salvar(jsonb_build_object('id', (select v from lin_p where k = 'esp'), 'cor', '', 'edicao', 'Bordada'))$$, 'Informe a cor', 'linum 2.11: cor vazia recusada');
select pg_temp.erro2($$select lin_variante_salvar(jsonb_build_object('produto_id', (select v from lin_p where k = 'saia'), 'cor', 'Natural', 'tamanho', 'PP, P, M, G, GG', 'edicao', 'Bordada'))$$, 'sem vírgula', 'linum 2.11: peça especial nova com vírgula recusada');
reset role;
select pg_temp.ok((select detalhes->'antes' = '{"cor":"Areia","tamanho":"M"}' and detalhes->'depois' = '{"cor":"Areia Clara","tamanho":"G"}'
   from auditoria where acao = 'linum_variante_alterada' order by id desc limit 1), 'linum 2.11: auditoria só com a cor e o tamanho (antes e depois)');
set role authenticated;
select lin_variante_salvar(jsonb_build_object('id', (select v from lin_p where k = 'esp'), 'cor', 'Areia', 'tamanho', 'M', 'edicao', 'Bordada', 'preco_venda', '450'));
select lin_movimentar((select v from lin_p where k = 'esp'), (select v from lin_ids where k = 'gav'), 'saida', 2);
-- excluir / desativar
select lin_movimentar((select v from lin_p where k = 'esp'), (select v from lin_ids where k = 'gav'), 'entrada', 1);
select pg_temp.erro2($$select lin_variante_excluir((select v from lin_p where k = 'esp'))$$, 'Desative em vez de excluir', 'linum produtos: variação com movimentação não se exclui');
select pg_temp.erro2($$select lin_produto_excluir((select v from lin_p where k = 'saia'))$$, 'não pode ser excluída', 'linum produtos: produto com movimentação não se exclui');
select lin_variante_ativar((select v from lin_p where k = 'esp'), false);
select pg_temp.ok((select count(*) = 0 from jsonb_array_elements(lin_estoque_ler()->'produtos') p, jsonb_array_elements(p->'variantes') x where x->>'id' = (select v::text from lin_p where k = 'esp')),
  'linum produtos: variação desativada some do estoque');
select lin_variante_excluir((select id from lin_variantes where cor = 'Verde'));
reset role;   -- a auditoria só a equipe Nervia lê
select pg_temp.ok((select count(*) = 0 from lin_variantes where cor = 'Verde') and (select count(*) = 1 from auditoria where acao = 'linum_variante_excluida'),
  'linum produtos: variação sem histórico se exclui (com auditoria)');
set role authenticated;
insert into lin_p values ('vazio', lin_produto_salvar('{"referencia":"VAZ01","descricao":"Sem uso"}'));
select lin_variantes_criar((select v from lin_p where k = 'vazio'), '{Cru}', '{U}');
select lin_produto_excluir((select v from lin_p where k = 'vazio'));
reset role;
select pg_temp.ok((select count(*) = 0 from lin_produtos where referencia = 'VAZ01')
  and (select count(*) = 1 from auditoria where acao = 'linum_produto_excluido') and (select count(*) >= 3 from auditoria where acao in ('linum_produto_criado', 'linum_produto_alterado')),
  'linum produtos: produto sem histórico se exclui; criar, alterar e excluir auditados');
set role authenticated;
-- vendedora não cadastra
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2($$select lin_produto_salvar('{"referencia":"V1","descricao":"V"}')$$, 'Somente o Dono', 'linum produtos: vendedora não cadastra produto');
select pg_temp.erro2($$select lin_variantes_criar((select v from lin_p where k = 'saia'), '{Azul}', '{G}')$$, 'Somente o Dono', 'linum produtos: vendedora não cria variação');
select pg_temp.erro2($$select lin_produto_excluir((select v from lin_p where k = 'saia'))$$, 'Somente o Dono', 'linum produtos: vendedora não exclui');
select pg_temp.erro2($$select lin_proximo_codigo()$$, 'permission', 'linum produtos: numeração só pelas funções');
reset role;
-- Sistema Linum: papel Estoque (cadastra, altera preço de venda e movimenta; nunca vê nem altera custo) e auditoria de tudo
reset role;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-00000000000d', 'estoque@linum.com.br');
insert into app_acessos values ('00000000-0000-0000-0000-00000000000d', 'linum');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select lin_membro_salvar('00000000-0000-0000-0000-00000000000d', 'estoque');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok((select lin_estoque_ler()->>'papel') = 'estoque', 'linum estoque: papel Estoque entra no app');
select pg_temp.ok((select count(*) = 0 from lin_produtos) and (select count(*) = 0 from lin_variantes), 'linum estoque: não lê as tabelas com custo');
select pg_temp.ok((select position('custo' in lin_catalogo()::text) = 0 and jsonb_array_length(lin_catalogo()->'produtos') >= 3
  and exists (select 1 from jsonb_array_elements(lin_catalogo()->'produtos') x where x->>'ativo' = 'false')),
  'linum estoque: catálogo completo (com inativos) sem custo');
select pg_temp.ok((select count(*) > 0 from lin_movimentos), 'linum estoque: vê o histórico de movimentações');
select lin_produto_salvar(jsonb_build_object('id', (select v from lin_p where k = 'saia'), 'referencia', 'SAI01', 'descricao', 'Saia Duna Longa',
  'preco_venda', '349', 'preco_custo', '1', 'ativo', true));
reset role;
update lin_produtos set preco_custo = 77 where referencia = 'SAI01';
set role authenticated;
select lin_produto_salvar(jsonb_build_object('id', (select v from lin_p where k = 'saia'), 'referencia', 'SAI01', 'descricao', 'Saia Duna Longa',
  'preco_venda', '359', 'preco_custo', '', 'ativo', true));
reset role;
select pg_temp.ok((select preco_venda = 359 and preco_custo = 77 from lin_produtos where referencia = 'SAI01'),
  'linum estoque: altera o preço de venda e o custo gravado pelo Dono fica como está');
set role authenticated;
insert into lin_p values ('novo', lin_produto_salvar('{"referencia":"EST01","descricao":"Peça do Estoque","preco_venda":"199","preco_custo":"50"}'));
select lin_variantes_criar((select v from lin_p where k = 'novo'), '{Cru}', '{P,M}');
insert into lin_p values ('esp2', lin_variante_salvar(jsonb_build_object('produto_id', (select v from lin_p where k = 'novo'), 'cor', 'Cru', 'tamanho', 'M', 'edicao', 'Pintada', 'preco_venda', '259', 'preco_custo', '90')));
reset role;
select pg_temp.ok((select preco_custo is null from lin_produtos where referencia = 'EST01') and (select preco_custo is null and preco_venda = 259 from lin_variantes where id = (select v from lin_p where k = 'esp2')),
  'linum estoque: cadastra peça e peça especial, mas o custo que ele manda é ignorado');
set role authenticated;
select lin_movimentar((select v from lin_p where k = 'esp2'), (select v from lin_ids where k = 'ipa'), 'entrada', 3, '2026-10-22', 'chegada');
reset role; select lin_transferir((select v from lin_p where k = 'esp2'), (select v from lin_ids where k = 'ipa'), (select v from lin_ids where k = 'gav'), 1, null, 'vitrine'); set role authenticated;
select lin_ajustar((select v from lin_p where k = 'esp2'), (select v from lin_ids where k = 'ipa'), 1, null, 'contagem');
reset role; insert into lin_p select 'estP', id from lin_variantes where produto_id = (select v from lin_p where k = 'novo') and tamanho = 'P'; set role authenticated;
select lin_variante_ativar((select v from lin_p where k = 'estP'), false);
select pg_temp.erro2($$select lin_membro_salvar('00000000-0000-0000-0000-00000000000d', 'dono')$$, 'Somente a equipe Nervia', 'linum estoque: não muda o próprio papel');
reset role;
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'linum_estoque_entrada' and user_id = '00000000-0000-0000-0000-00000000000d'
    and detalhes->>'papel_linum' = 'estoque' and detalhes->>'loja' = 'Ipanema' and detalhes->>'edicao' = 'Pintada' and (detalhes->>'saldo_depois')::int = 3)
  and (select count(*) = 1 from auditoria where acao = 'linum_estoque_transferencia' and detalhes->>'loja_destino' = 'Gávea')
  and (select count(*) = 1 from auditoria where acao = 'linum_estoque_ajuste' and user_id = '00000000-0000-0000-0000-00000000000d' and (detalhes->>'antes')::int = 2 and (detalhes->>'depois')::int = 1),
  'linum auditoria: entrada, transferência e ajuste no log com peça, loja, quem e papel');
select pg_temp.ok((select count(*) >= 1 from auditoria where acao = 'linum_variantes_criadas' and detalhes->>'referencia' = 'EST01')
  and (select count(*) = 1 from auditoria where acao = 'linum_peca_especial_criada' and detalhes->>'edicao' = 'Pintada' and not detalhes ? 'preco_custo')
  and (select count(*) = 1 from auditoria where acao = 'linum_variante_desativada' and detalhes->>'papel_linum' = 'estoque' and detalhes->>'referencia' = 'EST01')
  and (select count(*) >= 2 from auditoria where acao = 'linum_produto_alterado' and detalhes->>'papel_linum' = 'estoque' and position('preco_custo' in detalhes::text) = 0),
  'linum auditoria: cadastro de variações, peça especial, desativar e alterações no log (sem custo quando é o Estoque)');
select pg_temp.ok((select count(*) >= 1 from auditoria where acao = 'linum_produto_alterado' and detalhes->>'papel_linum' = 'dono' and position('preco_custo' in detalhes::text) > 0),
  'linum auditoria: alteração do Dono guarda o custo antes/depois');
select pg_temp.ok((select count(*) = 0 from auditoria where acao like 'linum_%' and jsonb_typeof(detalhes->'antes') = 'object' and (detalhes->'antes' = detalhes->'depois' or detalhes->'antes' ? 'id'))
  and (select (select array_agg(k order by k) from jsonb_object_keys(detalhes->'antes') k) = '{categoria,descricao,fornecedor,preco_custo,preco_venda}' and detalhes->>'referencia' = 'SAI01'
       from auditoria where acao = 'linum_produto_alterado' and detalhes->>'referencia' = 'SAI01' order by id limit 1)
  and (select count(*) = 1 from auditoria where acao = 'linum_produto_alterado' and detalhes->'depois'->>'descricao' = 'Saia Duna Longa'),
  'linum auditoria: antes/depois só com os campos que mudaram; salvar sem mudança não registra alteração');
select pg_temp.ok((select count(*) >= 3 from auditoria where acao like 'linum_estoque_%' and detalhes->>'papel_linum' = 'dono'), 'linum auditoria: movimentações do Dono também no log');
-- vendedora continua só consultando
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2('select lin_catalogo()', 'Somente o Dono ou o Estoque', 'linum estoque: vendedora não abre o cadastro');
select pg_temp.ok((select count(*) = 0 from lin_movimentos), 'linum estoque: vendedora não vê o histórico');
reset role;
-- Sistema Linum: Vendas e Clientes (boleta de venda)
reset role;
insert into lin_estoque values ('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'gav'), 5)
  on conflict (variante_id, loja_id) do update set quantidade = 5;
create temp table lin_vd (k text primary key, v text); grant all on lin_vd to authenticated;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora da Gávea
insert into lin_vd values ('cli', lin_cliente_salvar('{"nome":"Eglacy Rocha","telefone":"(21) 97902-3553","aniversario_dia":"21","aniversario_mes":"7","cpf":"123.456.789-01"}')::text);
select pg_temp.ok((select telefone = '21979023553' and cpf = '12345678901' and aniversario_dia = 21 and aniversario_mes = 7 and loja_id = (select v from lin_ids where k = 'gav')
  from lin_clientes where id = (select v from lin_vd where k = 'cli')::uuid), 'linum vendas: cliente com telefone e CPF só dígitos, aniversário e loja da vendedora');
select pg_temp.erro2($$select lin_cliente_salvar('{"nome":"Outra","cpf":"12345678901"}')$$, 'Este CPF já é do cliente Eglacy Rocha', 'linum vendas: CPF repetido recusado');
select pg_temp.erro2($$select lin_cliente_salvar('{"nome":"Outra","aniversario_dia":"31","aniversario_mes":"2"}')$$, 'aniversário inválida', 'linum vendas: aniversário inválido recusado');
select pg_temp.erro2($$select lin_cliente_salvar('{"nome":"Outra","telefone":"9999"}')$$, 'Telefone com DDD', 'linum vendas: telefone curto recusado');
-- venda da vendedora: 2 peças com 10% e desconto geral de 20 centavos, crédito em 6x
insert into lin_vd values ('v1', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'cliente_id', (select v from lin_vd where k = 'cli'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 2, 'valor_unitario', 440.10, 'desconto_pct', 10)),
  'desconto', 0.2, 'observacao', 'Niver 21/07', 'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito', 'valor', 880, 'parcelas', 6, 'cv', '000111222'))))::text);
reset role;
select pg_temp.ok((select valor_bruto = 978 and valor_itens = 880.20 and desconto = 0.20 and valor_total = 880 and pagamentos -> 0 ->> 'parcelas' = '6'
    and vendedora_id = '00000000-0000-0000-0000-00000000000c' and data = current_date from lin_vendas where id = (select v from lin_vd where k = 'v1')::bigint)
  and (select referencia = 'VES01' and cor = 'Azul' and tamanho = 'M' and preco_tabela = 489 and desconto_pct = 10 and valor_total = 880.20 from lin_venda_itens where venda_id = (select v from lin_vd where k = 'v1')::bigint)
  and (select quantidade = 3 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000002' and loja_id = (select v from lin_ids where k = 'gav'))
  and (select count(*) = 1 from lin_movimentos where tipo = 'venda' and observacao = 'Venda nº ' || (select v from lin_vd where k = 'v1')),
  'linum vendas: venda baixa o estoque, guarda a etiqueta, preço de tabela, desconto, total e parcelas');
set role authenticated;
select pg_temp.erro2($$select lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 489)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 400))))$$, 'é diferente do total da venda (R$ 489,00)', 'linum vendas: pagamento diferente do total recusado');
select pg_temp.erro2($$select lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 9, 'valor_unitario', 1)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 9))))$$, 'Estoque insuficiente: Vestido Mar Azul M tem 3', 'linum vendas: estoque insuficiente recusa a venda');
select pg_temp.erro2($$select lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'data', current_date - 10,
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 1)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 1))))$$, 'mais de 7 dias', 'linum vendas: vendedora não lança venda antiga');
select pg_temp.erro2($$select lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'vendedora_id', '00000000-0000-0000-0000-00000000000b',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 1)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 1))))$$, 'só registra as próprias vendas', 'linum vendas: vendedora não lança venda em nome de outra');
reset role;
select pg_temp.ok((select quantidade = 3 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000002' and loja_id = (select v from lin_ids where k = 'gav')),
  'linum vendas: venda recusada não mexe no estoque');
set role authenticated;
-- Dono lança a boleta antiga da vendedora (data passada, dinheiro + pix) e uma venda própria
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
insert into lin_vd values ('v2', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'vendedora_id', '00000000-0000-0000-0000-00000000000c',
  'data', current_date - 17, 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', '489')),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'dinheiro', 'valor', 89), jsonb_build_object('forma', 'pix', 'valor', 400))))::text);
insert into lin_vd values ('v3', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', '0')), 'pagamentos', '[]'::jsonb))::text);
select pg_temp.ok((select vendedora_nome <> '' and data = current_date - 17 and jsonb_array_length(pagamentos) = 2 from lin_vendas where id = (select v from lin_vd where k = 'v2')::bigint)
  and (select count(*) = 3 from lin_vendas), 'linum vendas: Dono lança boleta antiga em nome da vendedora, com duas formas de pagamento');
-- 2.24: o Dono corrige a data da venda (só a data, com motivo, auditoria)
select pg_temp.erro2($$select lin_venda_corrigir_data((select v from lin_vd where k = 'v2')::bigint, current_date + 1, 'lançada com a data errada')$$, 'não pode ser depois', 'linum vendas: data corrigida não passa do dia do registro');
select pg_temp.erro2($$select lin_venda_corrigir_data((select v from lin_vd where k = 'v2')::bigint, current_date - 20, 'x')$$, 'motivo', 'linum vendas: corrigir a data exige motivo');
select lin_venda_corrigir_data((select v from lin_vd where k = 'v2')::bigint, current_date - 20, 'Boleta era de três dias antes');
select pg_temp.ok((select data = current_date - 20 and valor_total = 489 from lin_vendas where id = (select v from lin_vd where k = 'v2')::bigint),
  'linum vendas: Dono corrige a data da venda');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2($$select lin_venda_corrigir_data((select v from lin_vd where k = 'v2')::bigint, current_date - 18, 'vendedora tentando')$$, 'Somente o Dono', 'linum vendas: vendedora não corrige a data');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
reset role;
select pg_temp.ok(exists (select 1 from auditoria where acao = 'linum_venda_data_corrigida' and detalhes -> 'depois' ->> 'data' = (current_date - 20)::text
              and detalhes -> 'antes' ->> 'data' = (current_date - 17)::text and detalhes ->> 'motivo' = 'Boleta era de três dias antes'),
  'linum vendas: correção da data na auditoria, com antes/depois e motivo');
select pg_temp.erro2($$update lin_vendas set data = current_date - 19 where id = (select v from lin_vd where k = 'v2')::bigint$$, 'Não pode ser alterada', 'linum vendas: fora da função a data continua imutável');
-- 3.27: a Dona (e a equipe Nervia) troca a vendedora da venda, com motivo; comissão recalculada; auditoria
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2($$select lin_venda_vendedora((select v from lin_vd where k = 'v2')::bigint, '00000000-0000-0000-0000-00000000000b', 'vendedora tentando')$$, 'Somente a Dona', 'linum 3.27: vendedora não troca a vendedora da venda');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2($$select lin_venda_vendedora((select v from lin_vd where k = 'v2')::bigint, '00000000-0000-0000-0000-00000000000b', 'x')$$, 'motivo', 'linum 3.27: trocar a vendedora exige motivo');
select pg_temp.erro2($$select lin_venda_vendedora((select v from lin_vd where k = 'v2')::bigint, '00000000-0000-0000-0000-00000000000c', 'mesma pessoa')$$, 'já está no nome', 'linum 3.27: mesma vendedora recusada');
select pg_temp.erro2($$select lin_venda_vendedora((select v from lin_vd where k = 'v2')::bigint, '00000000-0000-0000-0000-0000000000ff', 'pessoa de fora')$$, 'não está na equipe', 'linum 3.27: pessoa fora da equipe recusada');
select lin_venda_vendedora((select v from lin_vd where k = 'v2')::bigint, '00000000-0000-0000-0000-00000000000b', 'lançada no nome errado');
reset role;
select pg_temp.ok((select vendedora_id = '00000000-0000-0000-0000-00000000000b' and vendedora_nome <> '' and valor_total = 489
                     and comissao_pct = coalesce(_lin_comissao_pct('00000000-0000-0000-0000-00000000000b', loja_id, data), 0)
                     and comissao_valor = round((valor_total - coalesce(credito_usado, 0)) * comissao_pct / 100, 2)
                   from lin_vendas where id = (select v from lin_vd where k = 'v2')::bigint), 'linum 3.27: Dona troca a vendedora e a comissão é recalculada');
select pg_temp.ok(exists (select 1 from auditoria where acao = 'linum_venda_vendedora_trocada' and detalhes ->> 'motivo' = 'lançada no nome errado'
              and detalhes -> 'antes' ->> 'vendedora' <> detalhes -> 'depois' ->> 'vendedora'), 'linum 3.27: troca da vendedora na auditoria, com antes/depois');
select pg_temp.erro2($$update lin_vendas set vendedora_id = '00000000-0000-0000-0000-00000000000c' where id = (select v from lin_vd where k = 'v2')::bigint$$, 'Não pode ser alterada', 'linum 3.27: fora da função a vendedora continua imutável');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_venda_vendedora((select v from lin_vd where k = 'v2')::bigint, '00000000-0000-0000-0000-00000000000c', 'volta para a vendedora certa');
reset role;
select pg_temp.ok((select vendedora_id = '00000000-0000-0000-0000-00000000000c' from lin_vendas where id = (select v from lin_vd where k = 'v2')::bigint), 'linum 3.27: volta para a vendedora');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 2 from lin_vendas) and (select count(*) = 2 from lin_venda_itens), 'linum vendas: vendedora vê só as vendas dela');
select pg_temp.erro2($$select lin_venda_cancelar((select v from lin_vd where k = 'v1')::bigint, 'cliente desistiu')$$, 'Somente o Dono', 'linum vendas: vendedora não cancela');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- papel Estoque
select pg_temp.ok((select count(*) = 0 from lin_vendas) and (select count(*) = 1 from lin_clientes), 'linum vendas: Estoque não vê as vendas dos outros, mas vê os clientes');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2($$select lin_venda_cancelar((select v from lin_vd where k = 'v1')::bigint, 'x')$$, 'Informe o motivo', 'linum vendas: cancelar exige motivo');
select lin_venda_cancelar((select v from lin_vd where k = 'v1')::bigint, 'Cliente devolveu no mesmo dia');
select pg_temp.erro2($$select lin_venda_cancelar((select v from lin_vd where k = 'v1')::bigint, 'de novo, de novo')$$, 'já foi cancelada', 'linum vendas: não cancela duas vezes');
reset role;
select pg_temp.ok((select quantidade = 3 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000002' and loja_id = (select v from lin_ids where k = 'gav'))
  and (select cancelada_em is not null and motivo_cancelamento = 'Cliente devolveu no mesmo dia' from lin_vendas where id = (select v from lin_vd where k = 'v1')::bigint)
  and (select count(*) = 1 from lin_movimentos where tipo = 'devolucao' and quantidade = 2),
  'linum vendas: cancelamento devolve as peças e a venda fica no histórico como cancelada');
select pg_temp.erro2($$update lin_vendas set valor_total = 1 where id = (select v from lin_vd where k = 'v2')::bigint$$, 'não pode ser alterada', 'linum vendas: venda não se altera');
select pg_temp.erro2($$delete from lin_vendas where id = (select v from lin_vd where k = 'v2')::bigint$$, 'não se apaga', 'linum vendas: venda não se apaga');
select pg_temp.ok((select count(*) = 3 from auditoria where acao = 'linum_venda_registrada') and (select count(*) = 1 from auditoria where acao = 'linum_venda_cancelada')
  and (select count(*) = 1 from auditoria where acao = 'linum_cliente_criado')
  and (select detalhes -> 'itens' -> 0 ->> 'referencia' = 'VES01' from auditoria where acao = 'linum_venda_registrada' order by id limit 1),
  'linum vendas: venda, cancelamento e cliente na auditoria');
-- Sistema Linum: todos vendem em qualquer loja; comissão em % por pessoa (0 = sem comissão)
reset role;
insert into lin_estoque values ('20000000-0000-0000-0000-000000000003', (select v from lin_ids where k = 'ipa'), 4)
  on conflict (variante_id, loja_id) do update set quantidade = 4;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.erro2($$select lin_membro_salvar('00000000-0000-0000-0000-00000000000c', 'vendedora', null, 120)$$, 'de 0 a 100', 'linum comissão: % acima de 100 recusado');
select lin_membro_salvar('00000000-0000-0000-0000-00000000000c', 'vendedora', (select v from lin_ids where k = 'gav'), 3.5);
select lin_membro_salvar('00000000-0000-0000-0000-00000000000c', 'vendedora', null);   -- sem informar a comissão: mantém 3,5%
-- desde a 2.61 a comissão vem das regras por loja e período (lin_comissoes), não mais do % da equipe
select lin_comissao_salvar(jsonb_build_object('user_id', '00000000-0000-0000-0000-00000000000c', 'pct', 3.5,
  'lojas', jsonb_build_array((select v from lin_ids where k = 'gav'), (select v from lin_ids where k = 'ipa')), 'inicio', '2000-01-01'));
select pg_temp.ok((select (e->>'comissao_pct')::numeric = 3.5 from jsonb_array_elements(lin_equipe()) e where e->>'user_id' = '00000000-0000-0000-0000-00000000000c')
  and (select count(*) = 3 from jsonb_array_elements(lin_vendedoras())), 'linum comissão: % salvo na equipe; todos os membros aparecem entre quem vende');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora, sem loja principal
insert into lin_vd values ('v4', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1, 'valor_unitario', 359)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 359))))::text);
reset role;
select pg_temp.ok((select loja_id = (select v from lin_ids where k = 'ipa') and comissao_pct = 3.5 and comissao_valor = 12.57 from lin_vendas where id = (select v from lin_vd where k = 'v4')::bigint),
  'linum comissão: vendedora vende em qualquer loja e a venda guarda 3,5% = R$ 12,57');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque também vende, com 0% de comissão
insert into lin_vd values ('v5', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'cliente_id', (select v from lin_vd where k = 'cli'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1, 'valor_unitario', 359)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'debito', 'valor', 359, 'cv', '111333444'))))::text);
select pg_temp.ok((select count(*) = 1 from lin_vendas) and (select comissao_pct = 0 and comissao_valor = 0 from lin_vendas where id = (select v from lin_vd where k = 'v5')::bigint),
  'linum comissão: Estoque vende sem comissão (0%) e vê só a venda dele');
select pg_temp.ok((select count(*) = 0 from lin_produtos), 'linum comissão: quem é do Estoque continua sem ler o custo');
select pg_temp.erro2($$select lin_venda_cancelar((select v from lin_vd where k = 'v5')::bigint, 'teste de cancelamento')$$, 'Somente o Dono', 'linum comissão: Estoque não cancela venda');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 3 from lin_vendas) and (select count(*) = 0 from lin_vendas where vendedora_id <> '00000000-0000-0000-0000-00000000000c'),
  'linum comissão: vendedora vê só as vendas dela, de todas as lojas');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 5 from lin_vendas), 'linum comissão: Dono vê as vendas de todos');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select lin_membro_salvar('00000000-0000-0000-0000-00000000000c', 'vendedora', null, 5);
reset role;
select pg_temp.ok((select comissao_pct = 3.5 from lin_vendas where id = (select v from lin_vd where k = 'v4')::bigint),
  'linum comissão: mudar o % não altera as vendas já feitas');
select pg_temp.ok((select count(*) >= 1 from auditoria where acao = 'linum_papel_definido' and (detalhes->>'comissao_pct')::numeric = 5 and (detalhes->>'comissao_pct_antes')::numeric = 3.5)
  and (select (detalhes->>'comissao_valor')::numeric = 12.57 from auditoria where acao = 'linum_venda_registrada' and (detalhes->>'venda')::bigint = (select v from lin_vd where k = 'v4')::bigint),
  'linum comissão: troca do % e comissão da venda na auditoria');
-- Sistema Linum: Troca (a opção "Troca" da boleta)
reset role;
create temp table lin_tr (k text primary key, v text); grant all on lin_tr to authenticated;
create or replace function pg_temp.est(v uuid, l text) returns int language sql as $$
  select coalesce((select quantidade from lin_estoque where variante_id = v and loja_id = (select x.v from lin_ids x where x.k = l)), 0) $$;
insert into lin_tr values ('ini_g3', pg_temp.est('20000000-0000-0000-0000-000000000003', 'gav')::text), ('ini_g2', pg_temp.est('20000000-0000-0000-0000-000000000002', 'gav')::text);
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora, troca na Gávea a calça comprada na Ipanema (venda v4)
select pg_temp.ok((select (e->>'trocavel')::int = 1 and (e->>'valor_unitario')::numeric = 359 from jsonb_array_elements(lin_venda_trocavel((select v from lin_vd where k = 'v4')::bigint)->'itens') e),
  'linum troca: venda mostra o que ainda pode ser trocado e o valor pago');
select pg_temp.erro2($$select lin_troca_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'venda_id', (select v from lin_vd where k = 'v4'),
  'devolvidas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1)),
  'novas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 489)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 100))))$$, 'diferença de R$ 130,00', 'linum troca: diferença a pagar tem de fechar');
insert into lin_tr values ('t1', lin_troca_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'venda_id', (select v from lin_vd where k = 'v4'),
  'devolvidas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1, 'valor_unitario', 1)),
  'novas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 489)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito', 'valor', 130, 'parcelas', 2, 'cv', '111555666'))))::text);
reset role;
select pg_temp.ok((select valor_devolvido = 359 and valor_novas = 489 and diferenca = 130 and devolucao_forma is null and venda_id = (select v from lin_vd where k = 'v4')::bigint
    from lin_trocas where id = (select v from lin_tr where k = 't1')::bigint)
  and pg_temp.est('20000000-0000-0000-0000-000000000003', 'gav') = (select v from lin_tr where k = 'ini_g3')::int + 1
  and pg_temp.est('20000000-0000-0000-0000-000000000002', 'gav') = (select v from lin_tr where k = 'ini_g2')::int - 1
  and (select count(*) = 2 from lin_movimentos where observacao like 'Troca nº ' || (select v from lin_tr where k = 't1') || ' %'),
  'linum troca: devolvida volta e nova sai na loja da troca; valor da devolvida é o pago na venda; cliente paga a diferença');
select pg_temp.ok((select comissao_valor = 12.57 from lin_vendas where id = (select v from lin_vd where k = 'v4')::bigint), 'linum troca: comissão da venda original não muda');
set role authenticated;
select pg_temp.erro2($$select lin_troca_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'venda_id', (select v from lin_vd where k = 'v4'),
  'devolvidas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1)),
  'novas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 359)), 'pagamentos', '[]'::jsonb))$$,
  'só restam 0 peça', 'linum troca: não troca de novo a mesma peça da venda');
select pg_temp.erro2($$select lin_troca_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'venda_id', (select v from lin_vd where k = 'v4'),
  'devolvidas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1)),
  'novas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1)), 'pagamentos', '[]'::jsonb))$$,
  'não está na venda', 'linum troca: peça que não é da venda recusada');
select pg_temp.erro2($$select lin_troca_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'venda_id', (select v from lin_vd where k = 'v1'),
  'devolvidas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1)),
  'novas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1)), 'pagamentos', '[]'::jsonb))$$,
  'foi cancelada', 'linum troca: venda cancelada não tem troca');
-- compra antiga (sem venda no sistema): peça nova mais barata, a loja devolve a diferença
select pg_temp.erro2($$select lin_troca_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'),
  'devolvidas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1, 'valor_unitario', 400)),
  'novas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1, 'valor_unitario', 359)), 'pagamentos', '[]'::jsonb))$$,
  'Informe como a diferença de R$ 41,00 volta', 'linum troca: diferença a devolver exige a forma');
insert into lin_tr values ('t2', lin_troca_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'cliente_id', (select v from lin_vd where k = 'cli'),
  'devolvidas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1, 'valor_unitario', 400)),
  'novas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1, 'valor_unitario', 359)),
  'devolucao_forma', 'credito_loja', 'observacao', 'compra de antes do sistema'))::text);
reset role;
select pg_temp.ok((select diferenca = -41 and devolucao_forma = 'credito_loja' and venda_id is null and cliente_id is not null from lin_trocas where id = (select v from lin_tr where k = 't2')::bigint)
  and lin_cliente_saldo((select v from lin_vd where k = 'cli')::uuid) = 41,
  'linum troca: compra antiga, diferença de R$ 41 vira crédito na conta da cliente');
set role authenticated;
select pg_temp.erro2($$select lin_troca_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'),
  'devolvidas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1, 'valor_unitario', 1)),
  'novas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 99, 'valor_unitario', 0)), 'pagamentos', '[]'::jsonb))$$,
  'Estoque insuficiente', 'linum troca: sem estoque da peça nova a troca é recusada');
select pg_temp.ok((select count(*) = 2 from lin_trocas), 'linum troca: vendedora vê as trocas dela');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok((select count(*) = 0 from lin_trocas) and (select count(*) = 0 from lin_troca_itens), 'linum troca: os outros não veem as trocas dela');
select pg_temp.erro2($$select lin_troca_cancelar((select v from lin_tr where k = 't1')::bigint, 'motivo qualquer')$$, 'Somente o Dono', 'linum troca: só o Dono cancela');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 2 from lin_trocas), 'linum troca: Dono vê todas');
select lin_troca_cancelar((select v from lin_tr where k = 't1')::bigint, 'Lançada na venda errada');
reset role;
select pg_temp.ok(pg_temp.est('20000000-0000-0000-0000-000000000003', 'gav') = (select v from lin_tr where k = 'ini_g3')::int - 1   -- +1 e −1 da 1ª troca (cancelada) e −1 da 2ª
  and pg_temp.est('20000000-0000-0000-0000-000000000002', 'gav') = (select v from lin_tr where k = 'ini_g2')::int
  and (select (e->>'trocavel')::int = 1 from jsonb_array_elements(lin_venda_trocavel((select v from lin_vd where k = 'v4')::bigint)->'itens') e),
  'linum troca: cancelar desfaz o estoque e a peça da venda volta a poder ser trocada');
select pg_temp.erro2($$update lin_trocas set diferenca = 0 where id = (select v from lin_tr where k = 't2')::bigint$$, 'Não pode ser alterada', 'linum troca: troca não se altera');
select pg_temp.erro2($$delete from lin_troca_itens$$, 'não se apaga', 'linum troca: itens não se apagam');
select pg_temp.ok((select count(*) = 2 from auditoria where acao = 'linum_troca_registrada') and (select count(*) = 1 from auditoria where acao = 'linum_troca_cancelada'),
  'linum troca: registro e cancelamento na auditoria');
-- 2.4: crédito da cliente (devolução gera crédito; a venda usa; nota fiscal sem o crédito)
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
select pg_temp.erro2($$select lin_troca_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'),
  'devolvidas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1, 'valor_unitario', 200)),
  'devolucao_forma', 'credito_loja'))$$, 'identifique a cliente', 'linum crédito: crédito exige a cliente');
insert into lin_tr values ('d1', lin_troca_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'cliente_id', (select v from lin_vd where k = 'cli'),
  'devolvidas', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1, 'valor_unitario', 200)),
  'devolucao_forma', 'credito_loja'))::text);
select pg_temp.ok((lin_cliente_credito((select v from lin_vd where k = 'cli')::uuid)->>'saldo')::numeric = 241
  and jsonb_array_length(lin_cliente_credito((select v from lin_vd where k = 'cli')::uuid)->'extrato') = 2,
  'linum crédito: devolução sem peça levada vira crédito (saldo R$ 241, extrato com 2 lançamentos)');
select pg_temp.erro2($$select lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1, 'valor_unitario', 300)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito_loja', 'valor', 300))))$$, 'identifique a cliente', 'linum crédito: venda com crédito exige a cliente');
select pg_temp.erro2($$select lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'cliente_id', (select v from lin_vd where k = 'cli'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1, 'valor_unitario', 300)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito_loja', 'valor', 300))))$$, 'tem R$ 241,00 de crédito', 'linum crédito: não usa mais que o saldo');
insert into lin_tr values ('vc', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'cliente_id', (select v from lin_vd where k = 'cli'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1, 'valor_unitario', 300)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito_loja', 'valor', 200), jsonb_build_object('forma', 'pix', 'valor', 100))))::text);
select pg_temp.ok((select valor_total = 300 and credito_usado = 200 and valor_nf = 100 and comissao_valor = 3.5 from lin_vendas where id = (select v from lin_tr where k = 'vc')::bigint)
  and (lin_cliente_credito((select v from lin_vd where k = 'cli')::uuid)->>'saldo')::numeric = 41,
  'linum crédito: venda de R$ 300 com R$ 200 de crédito: paga R$ 100, nota fiscal de R$ 100, comissão só sobre R$ 100, saldo fica R$ 41');
select pg_temp.erro2($$select lin_credito_ajustar((select v from lin_vd where k = 'cli')::uuid, 50, 'vale de papel')$$, 'Somente o Dono', 'linum crédito: só o Dono ajusta');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono
select pg_temp.erro2($$select lin_troca_cancelar((select v from lin_tr where k = 'd1')::bigint, 'teste de cancelamento')$$, 'já usou parte do crédito', 'linum crédito: devolução com crédito já usado não se cancela');
select lin_venda_cancelar((select v from lin_tr where k = 'vc')::bigint, 'teste de cancelamento');
select pg_temp.ok((lin_cliente_credito((select v from lin_vd where k = 'cli')::uuid)->>'saldo')::numeric = 241, 'linum crédito: cancelar a venda devolve o crédito usado');
select lin_troca_cancelar((select v from lin_tr where k = 'd1')::bigint, 'teste de cancelamento');
select pg_temp.ok((lin_cliente_credito((select v from lin_vd where k = 'cli')::uuid)->>'saldo')::numeric = 41, 'linum crédito: cancelar a devolução tira o crédito');
select pg_temp.erro2($$select lin_credito_ajustar((select v from lin_vd where k = 'cli')::uuid, -50, 'tirar demais')$$, 'ficaria negativo', 'linum crédito: saldo nunca negativo');
select pg_temp.ok(lin_credito_ajustar((select v from lin_vd where k = 'cli')::uuid, 59, 'vale-troca de papel nº 12') = 100, 'linum crédito: ajuste do Dono (vale de papel)');
reset role;
select pg_temp.erro2($$delete from lin_creditos$$, 'não pode ser alterado', 'linum crédito: extrato é somente inclusão');
select pg_temp.erro2($$update lin_creditos set valor = 1$$, 'não pode ser alterado', 'linum crédito: extrato não se altera');
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'linum_credito_ajustado')
  and (select (detalhes->>'credito_gerado')::numeric = 200 from auditoria where acao = 'linum_troca_registrada' and (detalhes->>'troca')::bigint = (select v from lin_tr where k = 'd1')::bigint)
  and (select (detalhes->>'valor_nf')::numeric = 100 from auditoria where acao = 'linum_venda_registrada' and (detalhes->>'venda')::bigint = (select v from lin_tr where k = 'vc')::bigint),
  'linum crédito: crédito gerado, valor da nota e ajuste na auditoria');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';
select pg_temp.erro2($$select lin_cliente_credito((select v from lin_vd where k = 'cli')::uuid)$$, 'não tem acesso', 'linum crédito: login fora da Linum não vê');
select pg_temp.ok((select count(*) = 0 from lin_creditos), 'linum crédito: login fora da Linum não lê o extrato');
reset role;
-- 2.8: ajustes da peça vendida (bainha, cava…) com a costureira
select pg_temp.ok(_lin_dias_uteis('2026-10-23', 10) = '2026-11-06' and _lin_dias_uteis('2026-10-27', 1) = '2026-10-28', 'linum ajuste: 10 dias úteis a partir do dia seguinte (sexta 23/10 → 06/11)');
create temp table lin_aj (k text primary key, v text); grant all on lin_aj to authenticated;
insert into lin_aj select 'item', min(id)::text from lin_venda_itens where venda_id = (select v from lin_vd where k = 'v4')::bigint;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque não fez a venda
select pg_temp.erro2($$select lin_ajuste_registrar(jsonb_build_object('venda_item_id', (select v from lin_aj where k = 'item'), 'servico', 'bainha', 'costureira', 'Dona Rosa'))$$,
  'Só quem fez a venda', 'linum ajuste: só quem vendeu (ou o Dono) manda para ajuste');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora da venda v4
select pg_temp.erro2($$select lin_ajuste_registrar(jsonb_build_object('venda_item_id', (select v from lin_aj where k = 'item'), 'servico', 'bainha'))$$, 'Escolha a costureira', 'linum ajuste: exige a costureira');
select pg_temp.erro2($$select lin_ajuste_registrar(jsonb_build_object('venda_item_id', (select v from lin_aj where k = 'item'), 'servico', 'bainha', 'costureira', 'Dona Rosa', 'quantidade', 9))$$, 'Quantidade', 'linum ajuste: no máximo o que foi comprado');
insert into lin_aj select 'a1', lin_ajuste_registrar(jsonb_build_object('venda_item_id', (select v from lin_aj where k = 'item'), 'servico', 'Bainha 2 cm e apertar a cava',
  'costureira', 'Dona Rosa', 'valor_costureira', '25'))::text;
select pg_temp.ok((select situacao = 'na_costureira' and valor_costureira = 25 and costureira = 'Dona Rosa' and peca like '%CAL%'
    and prazo = _lin_dias_uteis((select data from lin_vendas where id = (select v from lin_vd where k = 'v4')::bigint), 10) from lin_ajustes where id = (select v from lin_aj where k = 'a1')::bigint),
  'linum ajuste: registrado com a costureira, valor e prazo padrão de 10 dias úteis');
select pg_temp.ok(jsonb_typeof(lin_costureiras()) = 'array' and coalesce(not (lin_costureiras()->0 ? 'preco_peca'), true), 'linum ajuste: lista de costureiras sem preço por peça para quem vende');
select pg_temp.erro2($$select lin_ajuste_andamento((select v from lin_aj where k = 'a1')::bigint, 'reabrir', 'x')$$, 'pronto na loja', 'linum ajuste: só reabre o que voltou');
select lin_ajuste_andamento((select v from lin_aj where k = 'a1')::bigint, 'pronto');
select lin_ajuste_andamento((select v from lin_aj where k = 'a1')::bigint, 'reabrir', 'bainha torta');
select lin_ajuste_andamento((select v from lin_aj where k = 'a1')::bigint, 'pronto', 'bainha refeita, conferida');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- quem está na loja entrega
select lin_ajuste_andamento((select v from lin_aj where k = 'a1')::bigint, 'entregue', '  cliente provou e gostou  ');
select pg_temp.erro2($$select lin_ajuste_andamento((select v from lin_aj where k = 'a1')::bigint, 'cancelar', 'teste')$$, 'já foi encerrado', 'linum ajuste: entregue não se cancela');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';
select pg_temp.ok((select count(*) = 0 from lin_ajustes), 'linum ajuste: login fora da Linum não vê');
reset role;
select pg_temp.ok((select situacao = 'entregue' and entregue_nome <> '' and observacao like '%bainha torta%' from lin_ajustes where id = (select v from lin_aj where k = 'a1')::bigint)
  and (select count(*) = 5 from auditoria where acao like 'linum_ajuste_%'),
  'linum ajuste: pronto, voltou para a costureira, pronto e entregue, tudo na auditoria');
-- 2.39: andamento (linha do tempo) e observação ao voltar e ao entregar
select pg_temp.ok((select pronto_obs = 'bainha refeita, conferida' and entrega_obs = 'cliente provou e gostou' from lin_ajustes where id = (select v from lin_aj where k = 'a1')::bigint)
  and (select string_agg(evento, '>' order by id) = 'enviado>pronto>reaberto>pronto>entregue' from lin_ajuste_eventos where ajuste_id = (select v from lin_aj where k = 'a1')::bigint)
  and (select texto = 'bainha torta' from lin_ajuste_eventos where ajuste_id = (select v from lin_aj where k = 'a1')::bigint and evento = 'reaberto')
  and (select texto = 'cliente provou e gostou' and criado_por = '00000000-0000-0000-0000-00000000000d' from lin_ajuste_eventos where ajuste_id = (select v from lin_aj where k = 'a1')::bigint and evento = 'entregue')
  and (select texto = 'Bainha 2 cm e apertar a cava' from lin_ajuste_eventos where ajuste_id = (select v from lin_aj where k = 'a1')::bigint and evento = 'enviado')
  and exists (select 1 from auditoria where acao = 'linum_ajuste_entregue' and detalhes ->> 'observacao' = 'cliente provou e gostou'),
  'linum 2.39: linha do tempo do ajuste (enviado, voltou, voltou para a costureira, voltou, entregue) com as observações');
select pg_temp.erro2($$update lin_ajuste_eventos set texto = 'x'$$, 'não pode ser alterado', 'linum 2.39: andamento não se altera');
select pg_temp.erro2($$delete from lin_ajuste_eventos$$, 'não pode ser alterado', 'linum 2.39: andamento não se apaga');
-- entregue direto (sem marcar a volta) registra a volta junto; cancelar com motivo
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
insert into lin_aj select 'a2', lin_ajuste_registrar(jsonb_build_object('venda_item_id', (select v from lin_aj where k = 'item'), 'servico', 'Apertar lateral', 'costureira', 'Dona Rosa'))::text;
insert into lin_aj select 'a3', lin_ajuste_registrar(jsonb_build_object('venda_item_id', (select v from lin_aj where k = 'item'), 'servico', 'Bainha', 'costureira', 'Dona Rosa'))::text;
select lin_ajuste_andamento((select v from lin_aj where k = 'a2')::bigint, 'entregue');
select pg_temp.erro2($$update lin_ajuste_eventos set texto = 'x'$$, 'permission denied', 'linum 2.39: a tela não grava andamento direto');
select pg_temp.erro2($$select lin_ajuste_andamento((select v from lin_aj where k = 'a3')::bigint, 'cancelar', '')$$, 'motivo', 'linum 2.39: cancelar continua exigindo motivo');
select lin_ajuste_andamento((select v from lin_aj where k = 'a3')::bigint, 'cancelar', 'cliente desistiu');
select pg_temp.ok((select string_agg(evento, '>' order by id) = 'enviado>pronto>entregue' from lin_ajuste_eventos where ajuste_id = (select v from lin_aj where k = 'a2')::bigint)
  and (select entrega_obs = '' from lin_ajustes where id = (select v from lin_aj where k = 'a2')::bigint)
  and (select string_agg(evento || ':' || texto, '>' order by id) = 'enviado:Bainha>cancelado:cliente desistiu' from lin_ajuste_eventos where ajuste_id = (select v from lin_aj where k = 'a3')::bigint),
  'linum 2.39: entregue sem marcar a volta registra a volta; observação é opcional; cancelado com o motivo');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';
select pg_temp.ok((select count(*) = 0 from lin_ajuste_eventos), 'linum 2.39: login fora da Linum não vê o andamento');
reset role;
set role anon;
select pg_temp.erro2('select * from apps_vitrine()', 'permission', 'anônimo não vê a vitrine');
reset role;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- Compras: aprovação por setor
reset role;
insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000000e1', 'sol@setores.com', '{"nome":"Sol Setores"}'),
  ('00000000-0000-0000-0000-0000000000e2', 'comp@setores.com', '{"nome":"Comp Setores"}'),
  ('00000000-0000-0000-0000-0000000000e3', 'gfin@setores.com', '{"nome":"Gerente Fin"}'),
  ('00000000-0000-0000-0000-0000000000e4', 'gmkt@setores.com', '{"nome":"Gerente Mkt"}'),
  ('00000000-0000-0000-0000-0000000000e5', 'dir@setores.com', '{"nome":"Diretor Setores"}'),
  ('00000000-0000-0000-0000-0000000000e6', 'ggeral@setores.com', '{"nome":"Gerente Geral"}');
insert into cmp_unidades (id, nome) values ('30000000-0000-0000-0000-000000000003', 'Unidade com setores');
insert into cmp_setores (id, unidade_id, nome, alcada_gerente) values
  ('31000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000003', 'Financeiro', 20000),
  ('31000000-0000-0000-0000-000000000002', '30000000-0000-0000-0000-000000000003', 'Marketing', null),
  ('31000000-0000-0000-0000-000000000003', '30000000-0000-0000-0000-000000000003', 'Comercial', null);
insert into cmp_membros (user_id, unidade_id, papel, setor_id) values
  ('00000000-0000-0000-0000-0000000000e1', '30000000-0000-0000-0000-000000000003', 'solicitante', null),
  ('00000000-0000-0000-0000-0000000000e2', '30000000-0000-0000-0000-000000000003', 'comprador', null),
  ('00000000-0000-0000-0000-0000000000e3', '30000000-0000-0000-0000-000000000003', 'gerente', '31000000-0000-0000-0000-000000000001'),
  ('00000000-0000-0000-0000-0000000000e4', '30000000-0000-0000-0000-000000000003', 'gerente', '31000000-0000-0000-0000-000000000002'),
  ('00000000-0000-0000-0000-0000000000e4', '30000000-0000-0000-0000-000000000003', 'gerente', '31000000-0000-0000-0000-000000000003'),
  ('00000000-0000-0000-0000-0000000000e5', '30000000-0000-0000-0000-000000000003', 'diretor', null),
  ('00000000-0000-0000-0000-0000000000e6', '30000000-0000-0000-0000-000000000003', 'gerente', null);
select pg_temp.ok((select count(*) = 2 from cmp_membros where user_id = '00000000-0000-0000-0000-0000000000e4'), 'setores: o mesmo login pode ser Gerente de dois setores');
select pg_temp.erro($$insert into cmp_membros (user_id, unidade_id, papel, setor_id) values ('00000000-0000-0000-0000-0000000000e2', '30000000-0000-0000-0000-000000000003', 'comprador', '31000000-0000-0000-0000-000000000001')$$,
  'cmp_membros_setor_so_gerente', 'setores: só o papel Gerente tem setor');
select pg_temp.erro($$insert into cmp_membros (user_id, unidade_id, papel, setor_id) values ('00000000-0000-0000-0000-0000000000e3', '30000000-0000-0000-0000-000000000003', 'gerente', '31000000-0000-0000-0000-000000000001')$$,
  'duplicate', 'setores: o mesmo papel no mesmo setor não repete');
select pg_temp.erro($$insert into cmp_membros (user_id, unidade_id, papel, setor_id) values ('00000000-0000-0000-0000-0000000000e3', pg_temp.id('itaipu')::uuid, 'gerente', '31000000-0000-0000-0000-000000000001')$$,
  'cmp_membros_setor_fk', 'setores: Gerente não recebe setor de outra unidade');
select pg_temp.ok((select count(*) = 3 from auditoria where acao = 'compras_setor_criado')
  and exists (select 1 from auditoria where acao = 'compras_papel_concedido' and detalhes->>'setor' = 'Marketing'), 'setores: criação e papel do setor na auditoria');

set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000000e1');
select pg_temp.ok((select count(*) = 3 from cmp_setores), 'setores: membro da unidade lê os setores dela');
select pg_temp.erro($$insert into cmp_requisicoes (unidade_id, grupo, titulo) values ('30000000-0000-0000-0000-000000000003', 'Outros', 'Sem setor')$$, 'Escolha o setor', 'setores: requisição sem setor é recusada quando a unidade tem setores');
select pg_temp.erro($$insert into cmp_requisicoes (unidade_id, grupo, titulo, setor_id) values ('30000000-0000-0000-0000-000000000003', 'Outros', 'x', gen_random_uuid())$$, 'Setor inativo ou de outra unidade', 'setores: setor desconhecido é recusado');
insert into cmp_requisicoes (unidade_id, grupo, titulo, setor_id) values ('30000000-0000-0000-0000-000000000003', 'Informática e tecnologia', 'Notebook do Financeiro', '31000000-0000-0000-0000-000000000001');
insert into ids select 's1', max(id)::text from cmp_requisicoes;
insert into cmp_requisicoes (unidade_id, grupo, titulo, setor_id) values ('30000000-0000-0000-0000-000000000003', 'Informática e tecnologia', 'Telão do Marketing', '31000000-0000-0000-0000-000000000002');
insert into ids select 's2', max(id)::text from cmp_requisicoes;
insert into cmp_requisicoes (unidade_id, grupo, titulo, setor_id) values ('30000000-0000-0000-0000-000000000003', 'Informática e tecnologia', 'Pedido no setor errado', '31000000-0000-0000-0000-000000000002');
insert into ids select 's3', max(id)::text from cmp_requisicoes;
select pg_temp.ok((select texto like '%(setor Financeiro)%' from cmp_historico where requisicao_id = pg_temp.id('s1')::bigint and acao = 'requisicao_criada'), 'setores: histórico da requisição mostra o setor');

-- três propostas em cada (30 mil)
select pg_temp.como('00000000-0000-0000-0000-0000000000e2');
select cmp_salvar_proposta(pg_temp.id(k)::bigint, pg_temp.id(f)::uuid, v, 0, 0, 5, 'À vista', 0, null, '')
  from (values ('s1', 'fa', 30000), ('s1', 'fb', 31000), ('s1', 'fc', 32000), ('s2', 'fa', 30000), ('s2', 'fb', 31000), ('s2', 'fc', 32000),
               ('s3', 'fa', 30000), ('s3', 'fb', 31000), ('s3', 'fc', 32000)) x(k, f, v);
select cmp_escolher(pg_temp.id(k)::bigint, (select id from cmp_propostas where requisicao_id = pg_temp.id(k)::bigint and fornecedor_id = pg_temp.id('fa')::uuid), '')
  from (values ('s1'), ('s2'), ('s3')) x(k);
select pg_temp.ok(cmp_enviar_aprovacao(pg_temp.id('s1')::bigint) = 'diretor', 'setores: Financeiro com limite próprio de 20 mil: 30 mil vai ao Gerente do setor e ao Diretor');
select pg_temp.ok(cmp_enviar_aprovacao(pg_temp.id('s2')::bigint) = 'gerente', 'setores: Marketing sem limite próprio usa o da unidade (50 mil): só o Gerente');
select pg_temp.ok((select texto like '%Gerente do setor Financeiro%' from cmp_historico where requisicao_id = pg_temp.id('s1')::bigint and acao = 'enviada_aprovacao'), 'setores: envio registra o Gerente do setor');

-- só o Gerente do setor (ou o geral) aprova
select pg_temp.como('00000000-0000-0000-0000-0000000000e4');
select pg_temp.erro('select cmp_decidir(' || pg_temp.id('s1') || ', true, '''', false)', 'Gerente do setor Financeiro', 'setores: Gerente do Marketing não aprova compra do Financeiro');
select pg_temp.como('00000000-0000-0000-0000-0000000000e5');
select pg_temp.erro('select cmp_decidir(' || pg_temp.id('s1') || ', true, '''', false)', 'Gerente do setor Financeiro', 'setores: Diretor não pula o Gerente do setor');
select pg_temp.como('00000000-0000-0000-0000-0000000000e3');
select pg_temp.erro('select cmp_decidir(' || pg_temp.id('s2') || ', true, '''', false)', 'Gerente do setor Marketing', 'setores: Gerente do Financeiro não aprova compra do Marketing');
select pg_temp.ok(cmp_decidir(pg_temp.id('s1')::bigint, true, 'ok', false) = 'aprovacao', 'setores: Gerente do Financeiro aprova e segue para o Diretor');
select pg_temp.ok((select texto like 'Aprovada pelo Gerente (Financeiro)%' from cmp_historico where requisicao_id = pg_temp.id('s1')::bigint and acao = 'aprovada_gerente'), 'setores: aprovação registra o setor do Gerente');
select pg_temp.como('00000000-0000-0000-0000-0000000000e5');
select pg_temp.ok(cmp_decidir(pg_temp.id('s1')::bigint, true, '', false) = 'aprovada', 'setores: Diretor aprova a segunda etapa');
select pg_temp.como('00000000-0000-0000-0000-0000000000e6');
select pg_temp.ok(cmp_decidir(pg_temp.id('s2')::bigint, true, '', false) = 'aprovada', 'setores: Gerente de todos os setores aprova qualquer setor (até a alçada, termina nele)');

-- setor errado: o comprador corrige antes da aprovação
select pg_temp.como('00000000-0000-0000-0000-0000000000e1');
select pg_temp.erro('select cmp_req_setor(' || pg_temp.id('s3') || ', ''31000000-0000-0000-0000-000000000001'')', 'precisa ser: comprador ou gerente', 'setores: solicitante não troca o setor');
select pg_temp.como('00000000-0000-0000-0000-0000000000e2');
select cmp_req_setor(pg_temp.id('s3')::bigint, '31000000-0000-0000-0000-000000000001');
select pg_temp.ok((select setor_id = '31000000-0000-0000-0000-000000000001' from cmp_requisicoes where id = pg_temp.id('s3')::bigint)
  and exists (select 1 from cmp_historico where requisicao_id = pg_temp.id('s3')::bigint and texto = 'Setor mudou de Marketing para Financeiro'), 'setores: comprador troca o setor e fica no histórico');
select pg_temp.como('00000000-0000-0000-0000-0000000000e4');
select pg_temp.erro('select cmp_cancelar(' || pg_temp.id('s3') || ', ''não precisa'')', 'gerente do setor Financeiro', 'setores: Gerente de outro setor não cancela');
select pg_temp.erro('select cmp_req_setor(' || pg_temp.id('s3') || ', ''31000000-0000-0000-0000-000000000002'')', 'só o Gerente desse setor', 'setores: Gerente de outro setor não puxa a requisição');

-- sem Gerente para o setor, não envia (a compra ficaria parada)
reset role;
delete from cmp_membros where user_id = '00000000-0000-0000-0000-0000000000e6';
update cmp_membros set setor_id = '31000000-0000-0000-0000-000000000002' where user_id = '00000000-0000-0000-0000-0000000000e3';
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000000e2');
select pg_temp.erro('select cmp_enviar_aprovacao(' || pg_temp.id('s3') || ')', 'Ninguém tem o papel de Gerente do setor Financeiro', 'setores: sem Gerente do setor (nem geral) não envia');
-- a automática nunca passa do limite do Gerente do setor (Comercial: Gerente até 1.000; automática da unidade: 5.000)
reset role;
update cmp_setores set alcada_gerente = 1000 where id = '31000000-0000-0000-0000-000000000003';
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000000e1');
insert into cmp_requisicoes (unidade_id, grupo, titulo, setor_id) values ('30000000-0000-0000-0000-000000000003', 'Informática e tecnologia', 'Monitor do Comercial', '31000000-0000-0000-0000-000000000003');
insert into ids select 's4', max(id)::text from cmp_requisicoes;
insert into cmp_requisicoes (unidade_id, grupo, titulo, setor_id) values ('30000000-0000-0000-0000-000000000003', 'Informática e tecnologia', 'Mouse do Comercial', '31000000-0000-0000-0000-000000000003');
insert into ids select 's5', max(id)::text from cmp_requisicoes;
select pg_temp.como('00000000-0000-0000-0000-0000000000e2');
select cmp_salvar_proposta(pg_temp.id(k)::bigint, pg_temp.id('fa')::uuid, v, 0, 0, 5, 'À vista', 0, null, ''), cmp_excecao(pg_temp.id(k)::bigint, 'Teste do limite da automática por setor.')
  from (values ('s4', 3000), ('s5', 800)) x(k, v);
select cmp_escolher(pg_temp.id(k)::bigint, (select id from cmp_propostas where requisicao_id = pg_temp.id(k)::bigint), '') from (values ('s4'), ('s5')) x(k);
select pg_temp.ok(cmp_enviar_aprovacao(pg_temp.id('s4')::bigint) = 'diretor', 'setores: 3 mil no Comercial (Gerente até 1 mil) não é automática mesmo com a automática da unidade em 5 mil');
select pg_temp.ok(cmp_enviar_aprovacao(pg_temp.id('s5')::bigint) = 'automatica', 'setores: até o limite do Gerente do setor a automática continua valendo');
reset role;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- e-mails (registro dos envios)
reset role;
insert into email_envios (tipo, para, assunto, ok) values ('teste', 'a@b.com', 'Teste', true);
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select pg_temp.ok((select count(*) = 1 from email_envios), 'e-mails: equipe Nervia lê o registro de envios');
select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.ok((select count(*) = 0 from email_envios), 'e-mails: cliente não lê o registro de envios');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select pg_temp.erro($$insert into email_envios (tipo, para, ok) values ('x', 'y@z.com', true)$$, 'permission', 'e-mails: nem a equipe grava pela tela (só as funções)');
reset role;
set role anon;
select pg_temp.erro('select * from email_envios', 'permission', 'e-mails: anônimo não lê');
reset role;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- Sistema Linum: CRM (clientes e possíveis clientes, histórico de contatos)
reset role;
insert into lin_estoque values ('20000000-0000-0000-0000-000000000003', (select v from lin_ids where k = 'ipa'), 5)
  on conflict (variante_id, loja_id) do update set quantidade = 5;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
insert into lin_vd values ('pos', lin_cliente_salvar('{"nome":"Paula Possível","telefone":"21988887777","situacao":"possivel","origem":"Instagram","interesses":"vestidos de linho"}')::text);
select pg_temp.ok((select situacao = 'possivel' and origem = 'Instagram' and responsavel_id = '00000000-0000-0000-0000-00000000000c' and proximo_contato is null
  from lin_clientes where id = (select v from lin_vd where k = 'pos')::uuid), 'linum crm: vendedora cadastra possível cliente e fica como responsável');
select pg_temp.erro2($$select lin_contato_registrar(jsonb_build_object('cliente_id', (select v from lin_vd where k = 'pos'), 'canal', 'whatsapp', 'resultado', 'vai_a_loja', 'texto', 'oi'))$$,
  'Escreva o que foi conversado', 'linum crm: contato sem texto recusado');
select pg_temp.erro2($$select lin_contato_registrar(jsonb_build_object('cliente_id', (select v from lin_vd where k = 'pos'), 'canal', 'pombo', 'resultado', 'vai_a_loja', 'texto', 'chamei para a loja'))$$,
  'como foi o contato', 'linum crm: canal desconhecido recusado');
select pg_temp.erro2($$select lin_contato_registrar(jsonb_build_object('cliente_id', (select v from lin_vd where k = 'pos'), 'canal', 'whatsapp', 'resultado', 'vai_a_loja', 'texto', 'chamei para a loja', 'proximo_contato', current_date - 2))$$,
  'hoje ou depois', 'linum crm: próximo contato no passado recusado');
insert into lin_vd values ('ct1', lin_contato_registrar(jsonb_build_object('cliente_id', (select v from lin_vd where k = 'pos'), 'canal', 'whatsapp', 'resultado', 'vai_a_loja',
  'texto', 'Mandei fotos da coleção nova; disse que passa sábado na Gávea.', 'proximo_contato', current_date + 3))::text);
select pg_temp.ok((select proximo_contato = current_date + 3 and ultimo_contato is not null from lin_clientes where id = (select v from lin_vd where k = 'pos')::uuid)
  and (select por_nome <> '' and canal = 'whatsapp' from lin_contatos where id = (select v from lin_vd where k = 'ct1')::bigint),
  'linum crm: contato registrado com quem fez e atualiza o próximo contato do cadastro');
select pg_temp.erro2($$update lin_contatos set texto = 'outra coisa' where id = (select v from lin_vd where k = 'ct1')::bigint$$, 'permission', 'linum crm: contato não se altera pela tela');
select pg_temp.erro2($$insert into lin_contatos (cliente_id, canal, resultado, texto) values ((select v from lin_vd where k = 'pos')::uuid, 'loja', 'outro', 'direto')$$, 'permission', 'linum crm: contato só pela função');
-- edição pela venda (sem campos do CRM) não apaga o acompanhamento
select lin_cliente_salvar(jsonb_build_object('id', (select v from lin_vd where k = 'pos'), 'nome', 'Paula Possível', 'telefone', '21988887777'));
select pg_temp.ok((select situacao = 'possivel' and origem = 'Instagram' and proximo_contato = current_date + 3 from lin_clientes where id = (select v from lin_vd where k = 'pos')::uuid),
  'linum crm: cadastro rápido da venda não mexe nos campos do acompanhamento');
select pg_temp.erro2($$select lin_cliente_salvar(jsonb_build_object('id', (select v from lin_vd where k = 'pos'), 'nome', 'Paula Possível', 'situacao', 'possivel', 'responsavel_id', '00000000-0000-0000-0000-0000000000ff'))$$,
  'alguém da equipe', 'linum crm: responsável de fora da equipe recusado');
-- quem compra vira cliente
insert into lin_vd values ('vpos', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'cliente_id', (select v from lin_vd where k = 'pos'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1, 'valor_unitario', 359)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 359))))::text);
select pg_temp.ok((select situacao = 'cliente' from lin_clientes where id = (select v from lin_vd where k = 'pos')::uuid), 'linum crm: possível cliente que compra vira cliente');
select pg_temp.ok((select resultado = 'comprou' and canal = 'loja' and por = '00000000-0000-0000-0000-00000000000c' and texto = 'Comprou na Ipanema — venda nº ' || (select v from lin_vd where k = 'vpos') || ': CAL01 Calça Areia Cru G'
   and proximo_contato is null from lin_contatos where venda_id = (select v from lin_vd where k = 'vpos')::bigint),
  'linum crm: a venda entra sozinha no histórico, com loja, nº e peças, sem o valor (pós-venda não marcado: já havia contato antes)');
select pg_temp.ok((select proximo_contato = current_date + 3 from lin_clientes where id = (select v from lin_vd where k = 'pos')::uuid),
  'linum crm: contato já marcado antes do pós-venda continua');
-- cliente sem nada marcado: a venda marca o pós-venda em 7 dias
insert into lin_vd values ('cli7', lin_cliente_salvar('{"nome":"Sônia Sete"}')::text);
insert into lin_vd values ('v7', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'cliente_id', (select v from lin_vd where k = 'cli7'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1, 'valor_unitario', 1234.5)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 1234.5))))::text);
select pg_temp.ok((select proximo_contato = (select data from lin_vendas where id = (select v from lin_vd where k = 'v7')::bigint) + 7 and ultimo_contato is not null
   from lin_clientes where id = (select v from lin_vd where k = 'cli7')::uuid)
  and (select texto like '%Pós-venda marcado para%' and texto not like '%R$%' and proximo_contato is not null from lin_contatos where venda_id = (select v from lin_vd where k = 'v7')::bigint),
  'linum crm: venda marca o pós-venda em 7 dias (sem valor no texto)');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono cancela
select lin_venda_cancelar((select v from lin_vd where k = 'v7')::bigint, 'Lançada por engano');
select pg_temp.ok((select count(*) = 1 from lin_contatos where venda_id = (select v from lin_vd where k = 'v7')::bigint and resultado = 'outro' and texto like 'Venda nº % cancelada. Motivo: Lançada por engano'),
  'linum crm: cancelamento da venda entra no histórico com o motivo');
select pg_temp.ok((select proximo_contato is null from lin_clientes where id = (select v from lin_vd where k = 'cli7')::uuid), 'linum crm: venda cancelada tira o pós-venda que tinha marcado');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
-- a equipe toda vê o histórico; quem não é da Linum não vê
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque
select pg_temp.ok((select count(*) = 2 from lin_contatos where cliente_id = (select v from lin_vd where k = 'pos')::uuid), 'linum crm: outra pessoa da equipe vê o histórico (contato + venda)');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';
select pg_temp.ok((select count(*) = 0 from lin_contatos), 'linum crm: login fora da Linum não vê contatos');
reset role;
select pg_temp.erro2($$delete from lin_contatos where id = (select v from lin_vd where k = 'ct1')::bigint$$, 'não pode ser alterado nem apagado', 'linum crm: histórico é somente inclusão (nem o dono do banco apaga)');
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'linum_contato_registrado' and detalhes->>'resultado' = 'vai_a_loja' and not (detalhes ? 'texto')),
  'linum crm: contato na auditoria (sem o texto da conversa)');
-- visita sem contato
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'motivos', jsonb_build_array()))$$, 'Escreva o que aconteceu', 'linum visita (2.53): visita vazia recusada');
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'motivos', jsonb_build_array('sei_la')))$$, 'por que não levou', 'linum visita: motivo desconhecido recusado');
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'motivos', jsonb_build_array('preco', 'outro')))$$, 'outro motivo', 'linum visita: Outro exige o motivo escrito');
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'motivos', jsonb_build_array('preco'), 'pessoas', 30))$$, 'de 1 a 20', 'linum visita: pessoas de 1 a 20');
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'motivos', jsonb_build_array('preco'), 'pecas', jsonb_build_array('20000000-0000-0000-0000-0000000000ff')))$$, 'não encontrada', 'linum visita: peça inexistente recusada');
insert into lin_vd values ('vis1', lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'motivos', jsonb_build_array('tamanho', 'outro', 'tamanho'), 'motivo_outro', 'Procurava linho mais grosso', 'faltou', 'M', 'pessoas', 2,
  'pecas', jsonb_build_array('20000000-0000-0000-0000-000000000003', '20000000-0000-0000-0000-000000000003')))::text);
select pg_temp.ok((select pessoas = 2 and faltou = 'M' and motivos = array['outro', 'tamanho'] and motivo_outro = 'Procurava linho mais grosso' and jsonb_array_length(pecas) = 1 and pecas->0->>'tamanho' is not null and por_nome <> ''
  and data = (now() at time zone 'America/Sao_Paulo')::date from lin_visitas where id = (select v from lin_vd where k = 'vis1')::bigint),
  'linum visita: vários motivos (sem repetir), Outro escrito, cópia da peça e data de Brasília');
select pg_temp.erro2($$insert into lin_visitas (loja_id, motivos) values ((select v from lin_ids where k = 'ipa'), array['preco'])$$, 'permission', 'linum visita: só pela função');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque: não vê a visita da vendedora
select pg_temp.ok((select count(*) = 0 from lin_visitas), 'linum visita: cada um vê só as próprias visitas');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono vê todas
select pg_temp.ok((select count(*) = 1 from lin_visitas), 'linum visita: o Dono vê todas');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'motivos', jsonb_build_array('preco')))$$, 'não tem acesso', 'linum visita: login fora da Linum não registra');
reset role;
select pg_temp.erro2($$delete from lin_visitas$$, 'não pode ser alterada', 'linum visita: somente inclusão');
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'linum_visita_registrada' and detalhes->'motivos' ? 'tamanho' and detalhes->>'motivo_outro' <> ''), 'linum visita: na auditoria');
-- linum 2.53: fluxo da loja (anotação livre, como chegou, gostou, vai voltar, contato opcional)
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'como_chegou', 'telepatia'))$$, 'Como chegou', 'linum 2.53: como chegou desconhecido recusado');
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'como_chegou', 'outro'))$$, 'como a pessoa chegou', 'linum 2.53: como chegou "outro" exige o texto');
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'volta', 'quem_sabe'))$$, 'Vai voltar', 'linum 2.53: vai voltar desconhecido recusado');
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'gostou', 'adorou'))$$, 'Gostou', 'linum 2.53: gostou desconhecido recusado');
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'observacao', 'Passou', 'proximo_contato', ((now() at time zone 'America/Sao_Paulo')::date + 3)::text))$$, 'com o contato', 'linum 2.53: retorno sem contato recusado');
insert into lin_vd values ('fx1', lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'pessoas', 3,
  'observacao', 'Amigas do panfleto, gostaram muito', 'como_chegou', 'panfleto', 'gostou', 'muito', 'volta', 'talvez', 'volta_quando', 'semana que vem'))::text);
select pg_temp.ok((select motivos = '{}' and como_chegou = 'panfleto' and gostou = 'muito' and volta = 'talvez' and volta_quando = 'semana que vem' and cliente_id is null and pessoas = 3
  from lin_visitas where id = (select v from lin_vd where k = 'fx1')::bigint), 'linum 2.53: visita só com anotação e marcações, sem motivo');
insert into lin_vd values ('fx2', lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'observacao', 'Só passou', 'volta', 'nao', 'volta_quando', 'nunca'))::text);
select pg_temp.ok((select volta_quando = '' from lin_visitas where id = (select v from lin_vd where k = 'fx2')::bigint), 'linum 2.53: "quando volta" só vale com sim/talvez');
-- com contato: a tela cadastra a possível cliente e manda o id
insert into lin_vd values ('fxc', lin_cliente_salvar(jsonb_build_object('nome', 'Visitante Fluxo 253', 'telefone', '21999990253', 'situacao', 'possivel', 'origem', 'Fluxo da loja – Vitrine'))::text);
select pg_temp.erro2($$select lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'observacao', 'x', 'cliente_id', (select v from lin_vd where k = 'fxc'), 'proximo_contato', '2020-01-01'))$$, 'hoje ou depois', 'linum 2.53: retorno no passado recusado');
insert into lin_vd values ('fx3', lin_visita_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'), 'observacao', 'Gostou da camisa, ficou grande',
  'como_chegou', 'vitrine', 'volta', 'sim', 'volta_quando', 'depois da viagem', 'pecas', jsonb_build_array('20000000-0000-0000-0000-000000000003'),
  'cliente_id', (select v from lin_vd where k = 'fxc'), 'aceite', true, 'proximo_contato', ((now() at time zone 'America/Sao_Paulo')::date + 3)::text))::text);
select pg_temp.ok((select cliente_id = (select v from lin_vd where k = 'fxc')::uuid from lin_visitas where id = (select v from lin_vd where k = 'fx3')::bigint)
  and (select proximo_contato = (now() at time zone 'America/Sao_Paulo')::date + 3 and novidades_aceite_em is not null and novidades_origem like 'Fluxo da loja%' and ultimo_contato is not null
       from lin_clientes where id = (select v from lin_vd where k = 'fxc')::uuid)
  and exists (select 1 from lin_contatos where cliente_id = (select v from lin_vd where k = 'fxc')::uuid and canal = 'loja' and resultado = 'veio_a_loja'
              and texto like '%fluxo nº ' || (select v from lin_vd where k = 'fx3') || '%' and texto like '%depois da viagem%'),
  'linum 2.53: com contato, visita ligada à cliente, anotação no histórico, retorno e autorização no CRM');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono vê o fluxo inteiro
select pg_temp.ok((select count(*) = 4 from lin_visitas), 'linum 2.53: o Dono vê todo o fluxo');
reset role;
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'linum_visita_registrada' and detalhes->>'como_chegou' = 'vitrine' and detalhes->>'cliente' = 'Visitante Fluxo 253'), 'linum 2.53: fluxo na auditoria');
select pg_temp.ok((select count(*) = 1 from lin_visitas where como_chegou = '' and volta = '' and gostou = '' and id = (select v from lin_vd where k = 'vis1')::bigint), 'linum 2.53: visita antiga continua igual');
-- ranking das vendedoras
set role authenticated;
create temp table if not exists lin_mes as select date_trunc('month', now() at time zone 'America/Sao_Paulo')::date as de;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono
select pg_temp.erro2($$select lin_nota_vendedora_salvar('00000000-0000-0000-0000-00000000000c', (select de from lin_mes), 5, '')$$, 'permission denied', 'linum ranking: sem nota da Dona (decisão da Gorette): não se dá mais nota');
create temp table lin_rk as select lin_ranking((select de from lin_mes), ((select de from lin_mes) + interval '1 month - 1 day')::date) as r;
select pg_temp.ok((select (r->>'dono')::boolean and jsonb_array_length(r->'participantes') = 2 from lin_rk)
  and (select (p->>'posicao')::int >= 1 and not (p ? 'dona') and (p->>'criterios')::int <= 3 and (p->>'valor') is not null and (p->>'final')::numeric between 1 and 5
         from lin_rk, jsonb_array_elements(r->'participantes') p where p->>'user_id' = '00000000-0000-0000-0000-00000000000c'),
  'linum ranking: Dono vê todas, com valor e nota final de 1 a 5 (três critérios, sem nota da Dona)');
select pg_temp.ok((select bool_and((p->>'vendas')::numeric between 1 and 5) and max((p->>'vendas')::numeric) = 5
   from lin_rk, jsonb_array_elements(r->'participantes') p where p->>'vendas' is not null),
  'linum ranking: quem mais vendeu tira 5 em vendas');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select (p->>'valor') is not null from jsonb_array_elements(lin_ranking((select de from lin_mes), ((select de from lin_mes) + interval '1 month - 1 day')::date)->'participantes') p where (p->>'eu')::boolean)
  and (select bool_and(p->>'valor' is null and p->>'final' is not null) from jsonb_array_elements(lin_ranking((select de from lin_mes), ((select de from lin_mes) + interval '1 month - 1 day')::date)->'participantes') p where not (p->>'eu')::boolean),
  'linum ranking: vendedora vê a posição e as notas de todas, mas valores só os dela');
select pg_temp.ok((select jsonb_array_length(lin_ranking(date_trunc('year', (select de from lin_mes))::date, (date_trunc('year', (select de from lin_mes)) + interval '1 year - 1 day')::date)->'participantes') = 2),
  'linum ranking: ranking do ano');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';
select pg_temp.erro2($$select lin_ranking(current_date, current_date)$$, 'não tem acesso', 'linum ranking: login fora da Linum não vê o ranking');
reset role;
-- produção: permissões, rolos, ficha, etapas, estoque e valores escondidos
create temp table lin_pd (k text primary key, v text); grant all on lin_pd to authenticated;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque, ainda sem a permissão Produção
select pg_temp.erro2($$select lin_producao_ler()$$, 'permissão Produção', 'linum produção: papel Estoque sozinho não vê a produção');
select pg_temp.erro2($$select lin_membro_permissoes('00000000-0000-0000-0000-00000000000d', array['producao'])$$, 'Somente a equipe Nervia', 'linum produção: só a Nervia dá permissão');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';   -- equipe Nervia
select pg_temp.erro2($$select lin_membro_permissoes('00000000-0000-0000-0000-00000000000d', array['caixa'])$$, 'Permissão inválida', 'linum produção: permissão desconhecida recusada');
select pg_temp.erro2($$select lin_membro_permissoes('00000000-0000-0000-0000-00000000000b', array['producao'])$$, 'já tem todas', 'linum produção: Dono já tem tudo');
select lin_membro_permissoes('00000000-0000-0000-0000-00000000000d', array['producao']);
select lin_membro_permissoes('00000000-0000-0000-0000-00000000000c', array['producao_valores']);
select pg_temp.ok((select permissoes = array['producao', 'producao_valores'] from lin_membros where user_id = '00000000-0000-0000-0000-00000000000c')
  and (select e->'permissoes' = '["producao"]' from jsonb_array_elements(lin_equipe()) e where e->>'user_id' = '00000000-0000-0000-0000-00000000000d'),
  'linum produção: valores vêm junto com produção; a equipe mostra as permissões');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono cadastra parceiros, metragem e rolos
insert into lin_pd values ('cort', lin_parceiro_salvar('{"nome":"Carlos Cortador","tipo":"cortador","telefone":"21977776666","preco_peca":"8"}')::text);
insert into lin_pd values ('cost', lin_parceiro_salvar('{"nome":"Maria Costureira","tipo":"costureira","preco_peca":"25"}')::text);
insert into lin_pd values ('lav',  lin_parceiro_salvar('{"nome":"Lavanderia Azul","tipo":"lavanderia","preco_peca":"5"}')::text);
insert into lin_pd values ('pass', lin_parceiro_salvar('{"nome":"Passadeira Rosa","tipo":"passadoria","preco_peca":"3"}')::text);
select lin_consumo_salvar(jsonb_build_object('produto_id', '10000000-0000-0000-0000-000000000002', 'consumo_metros', 2.0,
  'variantes', jsonb_build_object('20000000-0000-0000-0000-000000000003', 2.5)));
select pg_temp.ok((select consumo_metros = 2.5 from lin_variantes where id = '20000000-0000-0000-0000-000000000003') and (select consumo_metros = 2 from lin_produtos where id = '10000000-0000-0000-0000-000000000002'), 'linum produção: metragem do produto e do tamanho gravadas');
select pg_temp.erro2($$select lin_rolo_comprar('{"tecido":"Linho puro","metros":"0"}')$$, 'metros', 'linum produção: rolo sem metros recusado');
insert into lin_pd select 'rolos', lin_rolo_comprar('{"tecido":"Linho puro","cor":"Cru","metros":"30","quantidade":"2","valor_pago":"1200","fornecedor":"Tecelagem Exemplo"}')::text;
reset role;
select pg_temp.ok((select count(*) = 2 and min(codigo) like 'R-____-001' and sum(saldo) = 60 and sum(valor_pago) = 1200 from lin_rolos),
  'linum produção: compra de 2 rolos de 30 m (códigos R-ano-001/002, valor dividido)');
set role authenticated;
reset role;
insert into lin_pd select 'r1', id::text from lin_rolos where codigo like '%-001';
set role authenticated;
-- ficha: 4 Calça Cru G (2,5 m cada = 10 m)
select pg_temp.erro2($$select lin_ordem_criar(jsonb_build_object('itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 2))))$$,
  'Falta a metragem', 'linum produção: peça sem metragem não entra na ficha');
insert into lin_pd select 'f', lin_ordem_criar(jsonb_build_object('molde', 'Molde calça reta', 'loja_destino_id', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 4))))::text;
reset role;
insert into lin_pd select 'it', id::text from lin_ordem_itens where ordem_id = (select v from lin_pd where k = 'f')::bigint;
set role authenticated;
select pg_temp.erro2($$select lin_envio_criar(jsonb_build_object('ordem_id', (select v from lin_pd where k = 'f'), 'etapa', 'corte', 'parceiro_id', (select v from lin_pd where k = 'cost'),
  'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'quantidade', 4)), 'rolos', jsonb_build_array(jsonb_build_object('rolo_id', (select v from lin_pd where k = 'r1'), 'metros', 10))))$$,
  'não é de corte', 'linum produção: costureira não recebe corte');
select pg_temp.erro2($$select lin_envio_criar(jsonb_build_object('ordem_id', (select v from lin_pd where k = 'f'), 'etapa', 'costura', 'parceiro_id', (select v from lin_pd where k = 'cost'),
  'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'quantidade', 1))))$$,
  'disponíveis para costura', 'linum produção: não vai para a costura antes do corte');
select pg_temp.erro2($$select lin_envio_criar(jsonb_build_object('ordem_id', (select v from lin_pd where k = 'f'), 'etapa', 'corte', 'parceiro_id', (select v from lin_pd where k = 'cort'),
  'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'quantidade', 4)), 'rolos', jsonb_build_array(jsonb_build_object('rolo_id', (select v from lin_pd where k = 'r1'), 'metros', 31))))$$,
  'metragem suficiente', 'linum produção: rolo sem saldo recusado');
insert into lin_pd select 'ec', lin_envio_criar(jsonb_build_object('ordem_id', (select v from lin_pd where k = 'f'), 'etapa', 'corte', 'parceiro_id', (select v from lin_pd where k = 'cort'),
  'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'quantidade', 4)),
  'rolos', jsonb_build_array(jsonb_build_object('rolo_id', (select v from lin_pd where k = 'r1'), 'metros', 10))))::text;
reset role;
select pg_temp.ok((select saldo = 20 from lin_rolos where id = (select v from lin_pd where k = 'r1')::uuid), 'linum produção: o linho sai do rolo no envio ao corte');
set role authenticated;
select pg_temp.erro2($$select lin_envio_receber(jsonb_build_object('envio_id', (select v from lin_pd where k = 'ec'), 'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'recebidas', 3, 'perdas', 1))))$$,
  'motivo', 'linum produção: perda exige motivo');
select lin_envio_receber(jsonb_build_object('envio_id', (select v from lin_pd where k = 'ec'), 'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'recebidas', 3, 'perdas', 1, 'motivo', 'corte errado')),
  'sobra', jsonb_build_array(jsonb_build_object('rolo_id', (select v from lin_pd where k = 'r1'), 'metros', 1.5))));
reset role;
select pg_temp.ok((select status = 'recebido' from lin_envios where id = (select v from lin_pd where k = 'ec')::bigint)
  and (select saldo = 21.5 from lin_rolos where id = (select v from lin_pd where k = 'r1')::uuid)
  and _lin_disponivel((select v from lin_pd where k = 'it')::bigint, 'costura') = 3,
  'linum produção: conferência do corte (3 boas, 1 perdida, sobra volta ao rolo)');
set role authenticated;
-- costura dividida em duas remessas; recebimento parcial
insert into lin_pd select 'es', lin_envio_criar(jsonb_build_object('ordem_id', (select v from lin_pd where k = 'f'), 'etapa', 'costura', 'parceiro_id', (select v from lin_pd where k = 'cost'),
  'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'quantidade', 3))))::text;
select lin_envio_receber(jsonb_build_object('envio_id', (select v from lin_pd where k = 'es'), 'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'recebidas', 2))));
reset role;
select pg_temp.ok((select status = 'aberto' from lin_envios where id = (select v from lin_pd where k = 'es')::bigint), 'linum produção: recebimento parcial deixa a remessa aberta');
set role authenticated;
select pg_temp.erro2($$select lin_envio_receber(jsonb_build_object('envio_id', (select v from lin_pd where k = 'es'), 'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'recebidas', 2))))$$,
  'já voltaram', 'linum produção: não recebe mais do que foi');
select lin_envio_receber(jsonb_build_object('envio_id', (select v from lin_pd where k = 'es'), 'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'recebidas', 1))));
-- 2.7: lavagem e passadoria não têm mais remessa, só a marcação na ficha (opcional)
select pg_temp.erro2($$select lin_envio_criar(jsonb_build_object('ordem_id', (select v from lin_pd where k = 'f'), 'etapa', 'lavagem', 'parceiro_id', (select v from lin_pd where k = 'lav'),
  'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'quantidade', 3))))$$, 'disponíve', 'linum 2.7: não se envia mais para a lavagem');
select lin_ordem_marcar((select v from lin_pd where k = 'f')::bigint, 'lavagem', true);
select lin_ordem_marcar((select v from lin_pd where k = 'f')::bigint, 'passadoria', true);
select lin_ordem_marcar((select v from lin_pd where k = 'f')::bigint, 'passadoria', false);
select pg_temp.erro2($$select lin_ordem_marcar((select v from lin_pd where k = 'f')::bigint, 'corte', true)$$, 'Só lavagem e passadoria', 'linum 2.7: só lavagem e passadoria se marcam');
reset role;
select pg_temp.ok((select lavagem_em is not null and lavagem_nome <> '' and passadoria_em is null from lin_ordens where id = (select v from lin_pd where k = 'f')::bigint)
  and (select count(*) = 3 from auditoria where acao = 'linum_producao_marcada'),
  'linum 2.7: lavagem marcada, passadoria marcada e desmarcada, tudo na auditoria');
reset role;
create temp table lin_pd_est as select coalesce((select quantidade from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000003' and loja_id = (select v from lin_ids where k = 'gav')), 0) q;
set role authenticated;
select pg_temp.erro2($$select lin_ordem_entrada(jsonb_build_object('ordem_id', (select v from lin_pd where k = 'f'), 'loja_id', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'quantidade', 4))))$$, 'Só há 3', 'linum produção: só entra no estoque o que ficou pronto');
select lin_ordem_entrada(jsonb_build_object('ordem_id', (select v from lin_pd where k = 'f'), 'loja_id', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'it'), 'quantidade', 3))));
-- custo: linho 600/30 = 20 por metro × 2,5 = 50 + corte 8 + costura 25 = 83 (lavagem e passadoria sem remessa)
reset role;
select pg_temp.ok((select quantidade from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000003' and loja_id = (select v from lin_ids where k = 'gav')) = (select q from lin_pd_est) + 3
  and (select count(*) = 1 from lin_movimentos where tipo = 'producao' and quantidade = 3)
  and (select custo_unitario = 83 from lin_ordem_entradas)
  and (select status = 'concluida' from lin_ordens where id = (select v from lin_pd where k = 'f')::bigint),
  'linum produção: 3 peças entram no estoque da Gávea direto da costura, com custo de R$ 83, e a ficha fica concluída (1 perdida no corte)');
set role authenticated;
-- valores escondidos de quem só tem Produção
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok((select not (r->>'valores')::boolean and not (r->'parceiros'->0 ? 'preco_peca') and not (r->'rolos'->0 ? 'valor_pago')
    and (r->'ordens'->0->'itens'->0->>'custo') is null and not (r->'ordens'->0->'envios'->0 ? 'preco_peca') and not (r->'ordens'->0->'entradas'->0 ? 'custo_unitario')
    and jsonb_array_length(r->'ordens') = 1 from (select lin_producao_ler() r) x),
  'linum produção: quem só tem Produção opera sem ver valor do linho, preço por peça nem custo');
select pg_temp.erro2('select * from lin_rolos', 'permission', 'linum produção: tabelas não são lidas direto pela tela');
-- importar NF-e e tecido por quilo (o Estoque com Produção, sem valores: o valor da nota não é gravado)
select pg_temp.erro2($$select lin_rolos_importar_nfe('{"chave":"123","itens":[]}')$$, '44 dígitos', 'linum nfe: chave inválida recusada');
insert into lin_pd select 'nfe', lin_rolos_importar_nfe(jsonb_build_object('chave', '33261012345678000190550010000012341000012345', 'numero', '1234', 'fornecedor', 'Malharia Exemplo',
  'data', (now() at time zone 'America/Sao_Paulo')::date, 'itens', jsonb_build_array(
    jsonb_build_object('item', 1, 'tecido', 'Linho misto', 'cor', 'Areia', 'composicao', '55% Linho 45% Algodão', 'unidade', 'm', 'rolos', 2, 'total', 61, 'valor', 900),
    jsonb_build_object('item', 2, 'tecido', 'Malha de linho', 'cor', 'Cru', 'unidade', 'kg', 'rolos', 1, 'total', 12.5, 'valor', 500))))::text;
reset role;
select pg_temp.ok((select count(*) = 3 and sum(saldo) filter (where unidade = 'm') = 61 and sum(saldo) filter (where unidade = 'kg') = 12.5
    and (select count(*) = 2 from lin_rolos where composicao = '55% Linho 45% Algodão') and bool_and(nota = '1234' and fornecedor = 'Malharia Exemplo' and nfe_chave like '3326%' and valor_pago = 0) from lin_rolos where nfe_chave is not null),
  'linum nfe: 2 itens viram 3 rolos (2 × 30,5 m e 1 de 12,5 kg); sem a permissão de valores o valor não é gravado');
set role authenticated;
select pg_temp.erro2($$select lin_rolos_importar_nfe(jsonb_build_object('chave', '33261012345678000190550010000012341000012345', 'numero', '1234',
  'itens', jsonb_build_array(jsonb_build_object('item', 2, 'tecido', 'Malha de linho', 'unidade', 'kg', 'rolos', 1, 'total', 12.5))))$$,
  'já foi registrado', 'linum nfe: o mesmo item da mesma nota não entra duas vezes');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono: a peça é em metros; o rolo de malha foi comprado por quilo
select lin_consumo_salvar(jsonb_build_object('produto_id', '10000000-0000-0000-0000-000000000001', 'consumo_metros', 0.4));
insert into lin_pd select 'fk', lin_ordem_criar(jsonb_build_object('itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 5))))::text;
reset role;
insert into lin_pd select 'itk', id::text from lin_ordem_itens where ordem_id = (select v from lin_pd where k = 'fk')::bigint;
insert into lin_pd select 'rkg', id::text from lin_rolos where unidade = 'kg';
insert into lin_pd select 'rm', id::text from lin_rolos where nfe_item = 1 order by codigo limit 1;
set role authenticated;
select pg_temp.erro2($$select lin_envio_criar(jsonb_build_object('ordem_id', (select v from lin_pd where k = 'fk'), 'etapa', 'corte', 'parceiro_id', (select v from lin_pd where k = 'cort'),
  'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'itk'), 'quantidade', 5)),
  'rolos', jsonb_build_array(jsonb_build_object('rolo_id', (select v from lin_pd where k = 'rkg'), 'metros', 2))))$$,
  'rende 1 kg', 'linum kg: rolo comprado por quilo sem rendimento não vai para o corte');
select pg_temp.erro2($$select lin_rolo_rendimento((select v from lin_pd where k = 'rm')::uuid, 4)$$, 'só vale para rolo comprado por quilo', 'linum kg: rendimento só em rolo por quilo');
select lin_rolo_rendimento((select v from lin_pd where k = 'rkg')::uuid, 4);
select lin_envio_criar(jsonb_build_object('ordem_id', (select v from lin_pd where k = 'fk'), 'etapa', 'corte', 'parceiro_id', (select v from lin_pd where k = 'cort'),
  'itens', jsonb_build_array(jsonb_build_object('ordem_item_id', (select v from lin_pd where k = 'itk'), 'quantidade', 5)),
  'rolos', jsonb_build_array(jsonb_build_object('rolo_id', (select v from lin_pd where k = 'rkg'), 'metros', 2))));
reset role;
select pg_temp.ok((select saldo = 12 from lin_rolos where id = (select v from lin_pd where k = 'rkg')::uuid)
  and (select metros = 2 from lin_envio_rolos where rolo_id = (select v from lin_pd where k = 'rkg')::uuid)
  and (select count(*) = 1 from auditoria where acao = 'linum_rolo_rendimento'),
  'linum kg: 5 peças × 0,4 m = 2 m ÷ 4 m/kg = 0,5 kg saem do rolo de malha (rendimento na auditoria)');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
insert into lin_pd values ('ps', lin_parceiro_salvar(jsonb_build_object('id', (select v from lin_pd where k = 'cost'), 'nome', 'Maria Costureira', 'tipo', 'costureira', 'preco_peca', 999))::text);
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora com valores
select pg_temp.ok((select (r->>'valores')::boolean and (select (oo->'itens'->0->>'custo')::numeric from jsonb_array_elements(r->'ordens') oo where (oo->>'id') = (select v from lin_pd where k = 'f')) = 83
    and (select (p->>'preco_peca')::numeric = 25 from jsonb_array_elements(r->'parceiros') p where p->>'nome' = 'Maria Costureira') from (select lin_producao_ler() r) x),
  'linum produção: com Valores vê o custo; quem não tem valores não muda o preço por peça');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';
select pg_temp.erro2($$select lin_producao_ler()$$, 'permissão Produção', 'linum produção: login fora da Linum não vê');
reset role;
-- 2.2: editar os dados dos rolos (cor que a nota não traz), vários de uma vez; valor só com Valores
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque com Produção, sem valores
select pg_temp.erro2($$select lin_rolos_editar(jsonb_build_object('rolos', jsonb_build_array(jsonb_build_object('id', (select v from lin_pd where k = 'rm'), 'valor_pago', 10))))$$,
  'Valores da produção', 'linum rolo: sem Valores não altera o valor pago');
select pg_temp.erro2($$select lin_rolos_editar(jsonb_build_object('rolos', jsonb_build_array(jsonb_build_object('id', (select v from lin_pd where k = 'rm'), 'tecido', ' '))))$$,
  'informe o tecido', 'linum rolo: tecido vazio recusado');
select pg_temp.erro2($$select lin_rolos_editar(jsonb_build_object('rolos', jsonb_build_array(jsonb_build_object('id', (select v from lin_pd where k = 'rm'), 'data_compra', current_date + 5))))$$,
  'futuro', 'linum rolo: data da compra no futuro recusada');
select pg_temp.ok(lin_rolos_editar(jsonb_build_object('rolos', jsonb_build_array(
    jsonb_build_object('id', (select v from lin_pd where k = 'rm'), 'cor', 'Natural', 'tecido', 'Linho misto'),
    jsonb_build_object('id', (select v from lin_pd where k = 'rkg'), 'cor', 'Cru')))) = 1
  and lin_rolos_editar(jsonb_build_object('rolos', jsonb_build_array(jsonb_build_object('id', (select v from lin_pd where k = 'rkg'), 'composicao', '100% Linho')))) = 1,
  'linum rolo: só conta o rolo que mudou (o de malha já era Cru); composição editável');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';
select pg_temp.erro2($$select lin_rolos_editar(jsonb_build_object('rolos', jsonb_build_array(jsonb_build_object('id', (select v from lin_pd where k = 'rm'), 'cor', 'X'))))$$,
  'permissão Produção', 'linum rolo: login fora da Linum não edita');
select pg_temp.erro2($$select lin_variantes_criar('10000000-0000-0000-0000-000000000002', '{Musgo}', '{52}')$$, 'permissão Produção', 'linum 2.5: fora da Linum não cria cores e tamanhos');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora com a permissão Produção
select pg_temp.ok(lin_variantes_criar('10000000-0000-0000-0000-000000000002', '{Musgo}', '{52}') = 1, 'linum 2.5: quem tem a permissão Produção cria cores e tamanhos (na ficha)');
select pg_temp.ok((select (r->>'referencia') like 'NOVA-____-001' and (r->>'variantes')::int = 6 from (select lin_producao_peca_nova('{"descricao":"Bata Cadarço","cores":["Cru","Azul"],"tamanhos":["P","M","G"],"consumo_metros":"1.8"}') r) x),
  'linum 2.5: peça nova na ficha (referência automática NOVA-ano-001, 2 cores × 3 tamanhos)');
select pg_temp.ok((select lin_producao_peca_nova('{"descricao":"Saia Nova","referencia":"SN-1","cores":["Cru"],"tamanhos":["U"]}')->>'referencia') = 'SN-1', 'linum 2.5: peça nova com referência escolhida');
select pg_temp.erro2($$select lin_producao_peca_nova('{"descricao":"Outra","referencia":"sn-1","cores":["Cru"],"tamanhos":["U"]}')$$, 'Já existe um produto', 'linum 2.5: referência repetida recusada');
select pg_temp.erro2($$select lin_producao_peca_nova('{"descricao":"Sem cor","tamanhos":["U"]}')$$, 'ao menos uma cor', 'linum 2.5: peça nova exige cor e tamanho');
reset role;
select pg_temp.ok((select count(*) = 0 from lin_estoque e join lin_variantes v on v.id = e.variante_id join lin_produtos p on p.id = v.produto_id where p.descricao = 'Bata Cadarço' and e.quantidade > 0)
  and (select count(*) = 2 from auditoria where acao = 'linum_produto_criado' and (detalhes->>'pela_producao')::boolean),
  'linum 2.5: peça nova sem estoque e na auditoria');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono altera o valor
select lin_rolos_editar(jsonb_build_object('rolos', jsonb_build_array(jsonb_build_object('id', (select v from lin_pd where k = 'rm'), 'valor_pago', '450,50', 'observacoes', 'conferido'))));
reset role;
select pg_temp.ok((select cor = 'Natural' and tecido = 'Linho misto' and valor_pago = 450.50 and observacoes = 'conferido' and saldo = 30.5 from lin_rolos where id = (select v from lin_pd where k = 'rm')::uuid)
  and (select count(*) = 3 from auditoria where acao = 'linum_rolo_alterado') and (select composicao = '100% Linho' from lin_rolos where id = (select v from lin_pd where k = 'rkg')::uuid)
  and (select detalhes->'antes'->>'cor' = 'Areia' and detalhes->'depois'->>'cor' = 'Natural' and not (detalhes->'depois' ? 'tecido') from auditoria where acao = 'linum_rolo_alterado' order by id limit 1),
  'linum rolo: cor, valor e observação gravados sem mexer no saldo; auditoria só com o que mudou (antes e depois)');
select pg_temp.erro2($$delete from lin_rolo_movs$$, 'não pode ser alterado', 'linum produção: histórico do rolo é somente inclusão');
select pg_temp.ok((select count(distinct acao) >= 6 from auditoria where acao in ('linum_rolo_comprado', 'linum_parceiro_criado', 'linum_consumo_alterado', 'linum_producao_ficha_criada',
  'linum_producao_enviada', 'linum_producao_recebida', 'linum_producao_estoque')) and (select count(*) >= 2 from auditoria where acao = 'linum_papel_definido' and detalhes ? 'permissoes'),
  'linum produção: tudo na auditoria (inclusive as permissões)');

-- ---------------------------------------------------------------- linum 2.9: horário de trabalho
reset role;
create temp table lin_hcnt as select count(*) n from auditoria where acao = 'linum_papel_definido';
select pg_temp.ok(_lin_no_horario_em(null, null, now()), 'linum horário: sem horário = sem restrição');
select pg_temp.ok(_lin_no_horario_em('{"2":{"ini":"10:00","fim":"19:00"}}', null, '2026-10-27 12:00-03'), 'linum horário: terça 12h dentro');
select pg_temp.ok(_lin_no_horario_em('{"2":{"ini":"10:00","fim":"19:00"}}', null, '2026-10-27 09:46-03')
  and _lin_no_horario_em('{"2":{"ini":"10:00","fim":"19:00"}}', null, '2026-10-27 19:15-03'), 'linum horário: 15 min de folga antes e depois');
select pg_temp.ok(not _lin_no_horario_em('{"2":{"ini":"10:00","fim":"19:00"}}', null, '2026-10-27 09:40-03')
  and not _lin_no_horario_em('{"2":{"ini":"10:00","fim":"19:00"}}', null, '2026-10-27 19:20-03'), 'linum horário: fora da folga bloqueia');
select pg_temp.ok(not _lin_no_horario_em('{"2":{"ini":"10:00","fim":"19:00"}}', null, '2026-10-28 12:00-03'), 'linum horário: dia sem horário = folga (bloqueia)');
select pg_temp.ok(_lin_no_horario_em('{"2":{"ini":"10:00","fim":"19:00"}}', null, '2026-10-27 13:00Z'), 'linum horário: conta no fuso de Brasília (13h UTC = 10h)');
select pg_temp.ok(_lin_no_horario_em('{}', '2026-10-28 20:00-03', '2026-10-28 18:00-03') and not _lin_no_horario_em('{}', '2026-10-28 20:00-03', '2026-10-28 20:30-03'),
  'linum horário: liberação extra vale até a hora marcada');
select pg_temp.ok(_lin_no_horario_em('{"7":{"ini":"00:05","fim":"23:59"}}', null, '2026-11-01 00:01-03') and _lin_no_horario_em('{"7":{"ini":"00:05","fim":"23:59"}}', null, '2026-11-01 23:59:59-03'),
  'linum horário: perto da meia-noite não quebra');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
select pg_temp.erro2($$select lin_horario_salvar('00000000-0000-0000-0000-00000000000c', null)$$, 'Só o Dono', 'linum horário: vendedora não muda o próprio horário');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono
select pg_temp.erro2($$select lin_horario_salvar('00000000-0000-0000-0000-00000000000c', '{"1":{"ini":"19:00","fim":"10:00"}}')$$, 'antes da saída', 'linum horário: entrada depois da saída recusada');
select pg_temp.erro2($$select lin_horario_salvar('00000000-0000-0000-0000-00000000000c', '{"8":{"ini":"10:00","fim":"19:00"}}')$$, 'Dia da semana', 'linum horário: dia inválido recusado');
select pg_temp.erro2($$select lin_horario_salvar('00000000-0000-0000-0000-00000000000c', '{"1":{"ini":"25:00","fim":"26:00"}}')$$, 'HH:MM', 'linum horário: hora inválida recusada');
select pg_temp.erro2($$select lin_horario_salvar('00000000-0000-0000-0000-00000000000b', '{}')$$, 'não tem restrição', 'linum horário: Dono sem horário');
select lin_horario_salvar('00000000-0000-0000-0000-00000000000c', '{}');   -- nenhum dia: bloqueada
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok(lin_papel() is null and not lin_vende() and (select count(*) = 0 from lin_clientes), 'linum horário: fora do horário a vendedora não lê nada (policies)');
select pg_temp.erro2($$select lin_estoque_ler()$$, 'não tem acesso', 'linum horário: fora do horário o app recusa');
select pg_temp.ok((select (r->>'liberado')::boolean = false and (r->>'restrito')::boolean from (select lin_meu_horario() r) x), 'linum horário: a tela sabe que está fora do horário');
select lin_meu_horario();   -- segunda tentativa em 30 min não repete na auditoria
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 1 from jsonb_array_elements(lin_horarios()) e where e->>'user_id' = '00000000-0000-0000-0000-00000000000c' and not (e->>'agora')::boolean),
  'linum horário: o Dono vê quem está fora do horário');
select lin_horario_salvar('00000000-0000-0000-0000-00000000000c', '{}', now() + interval '2 hours');   -- liberação extra
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok(lin_papel() = 'vendedora' and (lin_meu_horario()->>'liberado')::boolean, 'linum horário: liberação extra abre o app');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_horario_salvar('00000000-0000-0000-0000-00000000000c', '{"1":{"ini":"00:00","fim":"23:59"},"2":{"ini":"00:00","fim":"23:59"},"3":{"ini":"00:00","fim":"23:59"},"4":{"ini":"00:00","fim":"23:59"},"5":{"ini":"00:00","fim":"23:59"},"6":{"ini":"00:00","fim":"23:59"},"7":{"ini":"00:00","fim":"23:59"}}');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok(lin_papel() = 'vendedora', 'linum horário: dentro do horário a vendedora entra');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_horario_salvar('00000000-0000-0000-0000-00000000000c', null);
reset role;
select pg_temp.ok((select count(*) = 4 from auditoria where acao = 'linum_horario_alterado')
  and (select count(*) = 1 from auditoria where acao = 'linum_fora_do_horario' and detalhes->>'papel_linum' = 'vendedora')
  and (select detalhes->'antes'->>'horario' is null and detalhes->'depois'->'horario' = '{}' from auditoria where acao = 'linum_horario_alterado' order by id limit 1)
  and (select count(*) from auditoria where acao = 'linum_papel_definido') = (select n from lin_hcnt),
  'linum horário: mudanças e tentativa fora do horário na auditoria (sem repetir como papel definido)');

-- ---------------------------------------------------------------- linum: cópia noturna
reset role;
select pg_temp.ok((select count(*) >= 1 from copias.lin_copias) and (select count(*) > 20 from copias.lin_dados where copia_id = (select min(id) from copias.lin_copias)),
  'linum cópia: a migração já faz a primeira cópia de todas as tabelas lin_');
create temp table lin_cp as select public.lin_copia_fazer('teste') id;
select pg_temp.ok((select (resumo->>'lin_produtos')::int = (select count(*) from lin_produtos) and (resumo->>'lin_estoque')::int = (select count(*) from lin_estoque) from copias.lin_copias where id = (select id from lin_cp)),
  'linum cópia: resumo com o nº de linhas de cada tabela');
select pg_temp.ok((select count(*) = (select count(*) from lin_estoque) from copias.lin_dados d, jsonb_populate_recordset(null::lin_estoque, d.linhas) r
                   join lin_estoque e on e.variante_id = r.variante_id and e.loja_id = r.loja_id and e.quantidade = r.quantidade
                   where d.copia_id = (select id from lin_cp) and d.tabela = 'lin_estoque'), 'linum cópia: o estoque volta igual pela cópia (jsonb_populate_recordset)');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2($$select lin_copia_fazer('x')$$, 'permission denied', 'linum cópia: login não faz cópia');
select pg_temp.erro2($$select count(*) from copias.lin_dados$$, 'permission denied', 'linum cópia: login não lê as cópias');
reset role;

-- ---------------------------------------------------------------- linum 2.15: referência provisória no cadastro de produto
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
create temp table lin_rp as select lin_produto_salvar('{"descricao":"Blusa sem referência"}') id;
select pg_temp.ok((select referencia ~ ('^NOVA-' || to_char(now() at time zone 'America/Sao_Paulo', 'YYYY') || '-002$') from lin_produtos where id = (select id from lin_rp)),
  'linum 2.15: produto novo sem referência recebe a provisória (continua a numeração da peça nova da Produção)');
select lin_produto_salvar('{"descricao":"Outra sem referência","referencia":"  "}');
select pg_temp.ok((select referencia like 'NOVA-____-003' from lin_produtos where descricao = 'Outra sem referência'), 'linum 2.15: a seguinte pega o próximo número');
select pg_temp.erro2($$select lin_produto_salvar(jsonb_build_object('id', (select id from lin_rp), 'descricao', 'Blusa sem referência'))$$,
  'Informe o código', 'linum 2.15: na edição a referência continua obrigatória');
select lin_produto_salvar(jsonb_build_object('id', (select id from lin_rp), 'referencia', 'B99', 'descricao', 'Blusa sem referência'));
reset role;
select pg_temp.ok((select referencia = 'B99' and codigo_barras is not null from lin_produtos where id = (select id from lin_rp))
  and (select count(*) = 2 from auditoria where acao = 'linum_produto_criado' and (detalhes->>'referencia_provisoria')::boolean),
  'linum 2.15: troca pela referência correta mantém o código de barras; auditoria marca a provisória');

-- ---------------------------------------------------------------- linum: cadastro pelo QR code (página da LINUM, sem login)
reset request.jwt.claim.sub;
set role anon;
set request.headers = '{"cf-connecting-ip":"177.1.2.3","user-agent":"CelularQR/1.0"}';
select pg_temp.erro2($$select lin_qr_cadastrar('{"nome":"Ana Paula","telefone":"21 99876-5432","origem":"ipanema"}')$$, 'autorização', 'linum QR: sem a autorização não cadastra');
select pg_temp.erro2($$select lin_qr_cadastrar('{"nome":"Ana","telefone":"9987","origem":"ipanema","aceite":true}')$$, 'WhatsApp com DDD', 'linum QR: telefone sem DDD recusado');
select pg_temp.erro2($$select lin_qr_cadastrar('{"nome":"Ana","telefone":"21998765432","aniversario_dia":"31","aniversario_mes":"2","aceite":true}')$$, 'Aniversário inválido', 'linum QR: aniversário 31/02 recusado');
select pg_temp.ok((lin_qr_cadastrar('{"nome":"  Ana   Paula ","telefone":"+55 (21) 99876-5432","aniversario_dia":"5","aniversario_mes":"3","origem":"ipanema","aceite":true}')->>'ok')::boolean,
  'linum QR: cadastro pela página (anon)');
select pg_temp.ok((lin_qr_cadastrar('{"nome":"Robô","telefone":"21911112222","aceite":true,"site":"http://spam"}')->>'ok')::boolean, 'linum QR: campo escondido preenchido finge sucesso');
select pg_temp.ok((select count(*) = 0 from lin_clientes), 'linum QR: anon continua sem ver clientes');
select pg_temp.erro2($$select count(*) from lin_contatos$$, 'permission denied', 'linum QR: anon não lê o histórico');
select pg_temp.erro2($$select count(*) from lin_qr_cadastros$$, 'permission denied', 'linum QR: anon não lê os cadastros');
reset role;
select pg_temp.ok((select nome = 'Ana Paula' and telefone = '21998765432' and situacao = 'possivel' and origem = 'QR code – vitrine de Ipanema'
                     and loja_id = (select id from lin_lojas where nome = 'Ipanema') and aniversario_dia = 5 and aniversario_mes = 3
                     and proximo_contato = (now() at time zone 'America/Sao_Paulo')::date + 1 and novidades_aceite_em is not null and criado_nome = 'Pelo QR code'
                   from lin_clientes where telefone = '21998765432')
  and (select count(*) = 0 from lin_clientes where telefone = '21911112222'),
  'linum QR: possível cliente com origem, loja de Ipanema, aniversário e próximo contato amanhã (robô não entra)');
select pg_temp.ok((select count(*) = 1 from lin_contatos c join lin_clientes k on k.id = c.cliente_id where k.telefone = '21998765432' and c.por_nome = 'Pelo QR code')
  and (select ip = '177.1.2.3' and novo and origem = 'ipanema' from lin_qr_cadastros order by id desc limit 1)
  and (select count(*) = 1 from auditoria where acao = 'linum_qr_cadastro' and papel = 'sistema' and ip = '177.1.2.3' and (detalhes->>'novo')::boolean),
  'linum QR: histórico do contato, registro com IP e auditoria');
-- telefone que já existe: não duplica, só anota (e a resposta é a mesma)
insert into lin_clientes (nome, telefone, situacao) values ('Beatriz Souza', '21977776666', 'cliente');
set role anon;
set request.headers = '{"cf-connecting-ip":"177.9.9.9","user-agent":"CelularQR/1.0"}';
select lin_qr_cadastrar('{"nome":"Bia","telefone":"21977776666","origem":"sacola","aceite":true}');
reset role;
select pg_temp.ok((select count(*) = 1 from lin_clientes where telefone = '21977776666')
  and (select nome = 'Beatriz Souza' and situacao = 'cliente' and loja_id is null and novidades_origem = 'sacola' and proximo_contato is not null from lin_clientes where telefone = '21977776666')
  and (select texto like '%sacola%(nome informado: Bia)%' from lin_contatos c join lin_clientes k on k.id = c.cliente_id where k.telefone = '21977776666'),
  'linum QR: cliente que já existe não duplica (nome e situação mantidos; anota no histórico)');
-- limite de 5 envios por hora no mesmo IP
set role anon;
set request.headers = '{"cf-connecting-ip":"177.5.5.5"}';
select lin_qr_cadastrar(jsonb_build_object('nome', 'Pessoa ' || i, 'telefone', '2190000000' || i, 'aceite', true)) from generate_series(1, 5) i;
select pg_temp.erro2($$select lin_qr_cadastrar('{"nome":"Pessoa 6","telefone":"21900000006","aceite":true}')$$, 'Muitos envios', 'linum QR: no máximo 5 envios por hora por IP');
reset role; reset request.headers;
select pg_temp.erro2($$update lin_qr_cadastros set origem = 'x'$$, 'não pode ser alterado', 'linum QR: registro somente inclusão');

-- ---------------------------------------------------------------- linum 2.18: custo das peças (ficha da planilha CUSTO 2025)
reset role; reset request.headers;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
create temp table lin_cu as select lin_custo_salvar(jsonb_build_object('ficha', 'A48', 'referencia', 'A48', 'descricao', 'Calça Marcel', 'materia', 'linho timotex',
  'qtd', 20, 'mp_metro', 78, 'gasto', '1.3', 'qtd_risco', 20, 'risco', 90, 'modelagem', 300, 'corte', 5, 'lavanderia', 3, 'costura', 20,
  'aviamentos', 7, 'passadoria', 3, 'logistica', 3, 'comissao', 34, 'pagamento', 80, 'venda', 869,
  'produto_id', (select id from lin_produtos order by referencia limit 1))) id;
select pg_temp.ok((select round(mp_peca, 2) = 101.40 and risco_peca = 4.5 and modelagem_peca = 15 and round(custo, 2) = 275.90 and criado_nome <> ''
                   from lin_custos where id = (select id from lin_cu)), 'linum custos: contas iguais às da planilha (A48: custo R$ 275,90)');
select lin_custo_salvar(jsonb_build_object('id', (select id from lin_cu), 'risco_peca_manual', 10));
select pg_temp.ok((select risco_peca = 10 and round(custo, 2) = 281.40 and descricao = 'Calça Marcel' from lin_custos where id = (select id from lin_cu)),
  'linum custos: risco por peça digitado vale no lugar da conta; campos não enviados ficam');
select lin_custo_salvar(jsonb_build_object('id', (select id from lin_cu), 'risco_peca_manual', ''));
select pg_temp.ok((select risco_peca = 4.5 from lin_custos where id = (select id from lin_cu)), 'linum custos: apagar o risco digitado volta à conta');
select pg_temp.erro2($$select lin_custo_salvar('{"ficha":"a48"}')$$, 'Já existe uma ficha', 'linum custos: nome de ficha repetido recusado');
select pg_temp.erro2($$select lin_custo_salvar('{"ficha":"X1","corte":"-2"}')$$, 'não pode ser negativo', 'linum custos: valor negativo recusado');
select pg_temp.erro2($$select lin_custo_salvar('{"descricao":"sem nome"}')$$, 'Dê um nome', 'linum custos: ficha sem nome recusada');
select lin_custo_salvar('{"ficha":"Cópia de A48","rascunho":true,"venda":"900"}');
select lin_custo_excluir((select id from lin_custos where ficha = 'Cópia de A48'));
reset role;
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'linum_custo_criado' and detalhes->>'ficha' = 'A48')
  and (select (detalhes->'antes'->>'risco_peca_manual') is null and (detalhes->'depois'->>'risco_peca_manual')::numeric = 10 and not (detalhes->'depois') ? 'descricao'
       from auditoria where acao = 'linum_custo_alterado' order by id limit 1)
  and (select count(*) = 1 from auditoria where acao = 'linum_custo_excluido' and detalhes->>'ficha' = 'Cópia de A48'),
  'linum custos: criada, alterada (só o que mudou) e excluída na auditoria');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok((select count(*) = 0 from lin_custos), 'linum custos: Estoque não vê os custos');
select pg_temp.erro2($$select lin_custo_salvar('{"ficha":"Z"}')$$, 'Somente o Dono', 'linum custos: Estoque não grava');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from lin_custos), 'linum custos: Vendedora não vê os custos');
select pg_temp.erro2($$select lin_custo_excluir((select id from lin_cu))$$, 'Somente o Dono', 'linum custos: Vendedora não exclui');
select pg_temp.erro2($$update lin_custos set venda = 1$$, 'permission denied', 'linum custos: tela não altera a tabela direto');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.ok((select count(*) = 1 from lin_custos), 'linum custos: equipe Nervia vê');
reset role;
reset request.jwt.claim.sub;
set role anon;
select pg_temp.erro2($$select count(*) from lin_custos$$, 'permission denied', 'linum custos: anon não lê');
reset role;
-- linum 2.19: levar preço e custo da ficha para o cadastro da peça
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_custo_salvar(jsonb_build_object('ficha', 'SemPeca', 'referencia', 'ZZ999', 'venda', 100, 'corte', 10));
select lin_custo_salvar(jsonb_build_object('ficha', 'Dupla', 'produto_id', (select produto_id from lin_custos where ficha = 'A48'), 'venda', 100, 'corte', 10));
select lin_custo_salvar(jsonb_build_object('ficha', 'Simulação', 'rascunho', true, 'produto_id', (select produto_id from lin_custos where ficha = 'A48'), 'venda', 100, 'corte', 10));
select pg_temp.erro2($$select lin_custos_aplicar(array[(select id from lin_custos where ficha = 'SemPeca')])$$, 'não tem peça no cadastro', 'linum 2.19: ficha sem peça recusada');
select pg_temp.erro2($$select lin_custos_aplicar(array[(select id from lin_custos where ficha = 'Simulação')])$$, 'cópia/simulação', 'linum 2.19: cópia não atualiza o cadastro');
select pg_temp.erro2($$select lin_custos_aplicar(array(select id from lin_custos where ficha in ('A48', 'Dupla')))$$, 'mesma peça', 'linum 2.19: duas fichas da mesma peça recusadas');
select pg_temp.ok((select lin_custos_aplicar(array[(select id from lin_custos where ficha = 'A48')])) = 1, 'linum 2.19: ficha aplicada');
reset role;
select pg_temp.ok((select p.preco_venda = 869 and p.preco_custo = 275.90 from lin_produtos p where p.id = (select produto_id from lin_custos where ficha = 'A48')),
  'linum 2.19: peça com o preço de venda e o custo da ficha');
select pg_temp.ok((select detalhes->>'pela_ficha_custo' = 'A48' and (detalhes->'depois'->>'preco_custo')::numeric = 275.90 from auditoria where acao = 'linum_produto_alterado' order by id desc limit 1),
  'linum 2.19: auditoria com a ficha, antes e depois');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.erro2($$select lin_custos_aplicar(array[(select id from lin_custos limit 1)])$$, 'Somente o Dono', 'linum 2.19: Estoque não aplica');
select pg_temp.erro2($$select lin_custo_enviar((select id from lin_custos where ficha = 'SemPeca'))$$, 'Somente o Dono', 'linum 2.19: Estoque não envia para Produtos');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((lin_custo_enviar((select id from lin_custos where ficha = 'SemPeca'))->>'criado')::boolean, 'linum 2.19: ficha sem peça cria a peça em Produtos');
select pg_temp.ok((lin_custo_enviar((select id from lin_custos where ficha = 'SemPeca'))->>'criado')::boolean = false, 'linum 2.19: enviar de novo só atualiza');
select pg_temp.erro2($$select lin_custo_enviar((select id from lin_custos where ficha = 'Simulação'))$$, 'cópia/simulação', 'linum 2.19: cópia não vai para Produtos');
reset role;
select pg_temp.ok((select p.preco_venda = 100 and p.preco_custo = 10 and p.codigo_barras is not null and p.ativo from lin_produtos p where p.referencia = 'ZZ999')
  and (select produto_id is not null from lin_custos where ficha = 'SemPeca')
  and (select count(*) = 1 from auditoria where acao = 'linum_produto_criado' and detalhes->>'pela_ficha_custo' = 'SemPeca'),
  'linum 2.19: peça nova com preço, custo, código de barras, ligada à ficha e na auditoria');
-- linum 2.20: ficha de peça especial (artesanal) atualiza só as variações com essa edição
insert into lin_variantes (produto_id, cor, tamanho, edicao, preco_venda)
  select produto_id, 'Cru', t, 'Pintura Artesanal', 900 from lin_custos, unnest(array['P','M']) t where ficha = 'A48';
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_custo_salvar(jsonb_build_object('ficha', 'A48 artesanal', 'produto_id', (select produto_id from lin_custos where ficha = 'A48'), 'edicao', 'pintura artesanal ',
  'venda', 1299, 'corte', 400));
select lin_custo_salvar(jsonb_build_object('ficha', 'A48 bordada', 'produto_id', (select produto_id from lin_custos where ficha = 'A48'), 'edicao', 'Bordada', 'venda', 999, 'corte', 300));
select pg_temp.erro2($$select lin_custos_aplicar(array[(select id from lin_custos where ficha = 'A48 bordada')])$$, 'não tem peças especiais', 'linum 2.20: edição que a peça não tem é recusada');
select pg_temp.ok((select lin_custos_aplicar(array(select id from lin_custos where ficha in ('A48', 'A48 artesanal')))) = 2, 'linum 2.20: a peça normal e a artesanal juntas (não conflitam)');
reset role;
select pg_temp.ok((select count(*) = 2 from lin_variantes v where v.edicao = 'Pintura Artesanal' and v.preco_venda = 1299 and v.preco_custo = 400)
  and (select p.preco_venda = 869 from lin_produtos p where p.id = (select produto_id from lin_custos where ficha = 'A48'))
  and (select count(*) = 1 from auditoria where acao = 'linum_variante_alterada' and detalhes->>'pela_ficha_custo' = 'A48 artesanal' and (detalhes->>'variacoes')::int = 2),
  'linum 2.20: preço e custo só nas peças especiais da edição; a peça normal fica com o preço dela; auditoria');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_custo_salvar('{"ficha":"Nova artesanal","referencia":"ZZ888","edicao":"Artesanal","venda":500,"corte":100}');
select pg_temp.erro2($$select lin_custo_enviar((select id from lin_custos where ficha = 'Nova artesanal'))$$, 'cadastre a peça em Produtos primeiro', 'linum 2.20: peça especial de peça inexistente não cria peça');
reset role;
-- linum 2.21: ficha de versão sem a peça especial escolhida não mexe na peça normal
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_custo_salvar(jsonb_build_object('ficha', 'A48 bordada2', 'versao', 'bordada', 'produto_id', (select produto_id from lin_custos where ficha = 'A48'), 'venda', 1999, 'corte', 500));
select pg_temp.erro2($$select lin_custos_aplicar(array[(select id from lin_custos where ficha = 'A48 bordada2')])$$, 'escolha na ficha a peça especial', 'linum 2.21: versão sem peça especial é recusada (aplicar)');
select pg_temp.erro2($$select lin_custo_enviar((select id from lin_custos where ficha = 'A48 bordada2'))$$, 'escolha na ficha a peça especial', 'linum 2.21: versão sem peça especial é recusada (enviar)');
select lin_custo_salvar(jsonb_build_object('id', (select id from lin_custos where ficha = 'A48'), 'versao', 'A48'));
select pg_temp.ok((select lin_custos_aplicar(array[(select id from lin_custos where ficha = 'A48')])) = 1, 'linum 2.21: versão igual ao nome da ficha não trava');
reset role;
select pg_temp.ok((select preco_venda = 869 from lin_produtos where id = (select produto_id from lin_custos where ficha = 'A48')), 'linum 2.21: a peça normal continua com o preço dela');
-- linum 2.22: histórico de preços (gatilhos em lin_produtos e lin_variantes)
select pg_temp.ok((select count(*) >= 1 from lin_precos_hist where produto_id = (select produto_id from lin_custos where ficha = 'A48') and variante_id is null and origem = 'ficha de custo A48' and preco_venda = 869)
  and (select count(*) = 2 from lin_precos_hist where edicao = 'Pintura Artesanal' and origem = 'ficha de custo A48 artesanal' and preco_venda = 1299 and preco_venda_antes = 900),
  'linum 2.22: preço da ficha de custo vai para o histórico, da peça e das peças especiais, com antes e origem');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_produto_salvar(jsonb_build_object('id', (select produto_id from lin_custos where ficha = 'A48'), 'referencia', (select referencia from lin_produtos where id = (select produto_id from lin_custos where ficha = 'A48')),
  'descricao', (select descricao from lin_produtos where id = (select produto_id from lin_custos where ficha = 'A48')), 'preco_venda', '899', 'preco_custo', '275.9'));
reset role;
select pg_temp.ok((select origem = 'cadastro' and preco_venda_antes = 869 and preco_venda = 899 and quem_nome <> '' from lin_precos_hist
                    where produto_id = (select produto_id from lin_custos where ficha = 'A48') and variante_id is null order by id desc limit 1),
  'linum 2.22: mudança pelo cadastro entra no histórico com quem fez');
select pg_temp.erro2($$update lin_precos_hist set preco_venda = 1$$, 'não pode ser alterado', 'linum 2.22: histórico somente inclusão');
select set_config('teste.pid', (select produto_id::text from lin_custos where ficha = 'A48'), false);
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok((select jsonb_array_length(h) > 0 and not (h->0 ? 'preco_custo') from (select lin_precos_historico(current_setting('teste.pid')::uuid) h) x),
  'linum 2.22: Estoque vê o histórico de venda, sem o custo');
select pg_temp.ok((select count(*) = 0 from lin_precos_hist), 'linum 2.22: Estoque não lê a tabela (custo)');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2($$select lin_precos_historico((select id from lin_produtos limit 1))$$, 'Somente o Dono ou o Estoque', 'linum 2.22: Vendedora não vê o histórico');
reset role;
-- linum 2.25: lucro das vendas (custo valendo na hora da venda)
select pg_temp.ok(_lin_custo_em(current_setting('teste.pid')::uuid, null, now()) = 275.9
  and _lin_custo_em(current_setting('teste.pid')::uuid, null, '2000-01-01') is not distinct from
      (select preco_custo_antes from lin_precos_hist where produto_id = current_setting('teste.pid')::uuid and variante_id is null order by vale_desde, id limit 1),
  'linum 2.25: custo na hora da venda pelo histórico (depois e antes do primeiro registro)');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) > 0 and sum(vendido) = (select sum(valor_total) from lin_vendas where cancelada_em is null and data >= current_date - 60)
                     and bool_and(tabela >= vendido) from lin_lucro_itens(current_date - 60, current_date)),
  'linum 2.25: Dono vê o lucro: vendido por peça soma o valor pago das vendas (desconto geral rateado)');
select pg_temp.erro2($$select * from lin_lucro_itens(current_date, current_date - 1)$$, 'Informe o período', 'linum 2.25: período invertido recusado');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2($$select * from lin_lucro_itens(current_date - 60, current_date)$$, 'Somente o Dono', 'linum 2.25: vendedora não vê o lucro');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.erro2($$select * from lin_lucro_itens(current_date - 60, current_date)$$, 'Somente o Dono', 'linum 2.25: Estoque não vê o lucro');
reset role;
-- linum 2.30: classificação tributária no produto
select pg_temp.ok((select count(*) = 70 and count(*) filter (where cest is not null) = 4 from lin_classificacoes), 'linum 2.30: 70 classificações carregadas');
select set_config('teste.cl1', (select id::text from lin_classificacoes where ordem = 103), false),
       set_config('teste.cl2', (select id::text from lin_classificacoes where ordem = 511), false);
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select set_config('teste.pcl', lin_produto_salvar(jsonb_build_object('referencia', 'CL01', 'descricao', 'Vestido classificado', 'preco_venda', '100',
  'classificacao_id', current_setting('teste.cl1')))::text, false);
select pg_temp.ok((select classificacao_id::text = current_setting('teste.cl1') from lin_produtos where id = current_setting('teste.pcl')::uuid), 'linum 2.30: produto novo com classificação');
select lin_produto_salvar(jsonb_build_object('id', current_setting('teste.pcl'), 'referencia', 'CL01', 'descricao', 'Vestido classificado', 'preco_venda', '110'));
select pg_temp.ok((select classificacao_id::text = current_setting('teste.cl1') from lin_produtos where id = current_setting('teste.pcl')::uuid), 'linum 2.30: salvar sem a chave mantém a classificação');
select lin_produto_salvar(jsonb_build_object('id', current_setting('teste.pcl'), 'referencia', 'CL01', 'descricao', 'Vestido classificado', 'preco_venda', '110', 'classificacao_id', current_setting('teste.cl2')));
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- papel Estoque
select pg_temp.ok((select count(*) = 70 from lin_classificacoes)
  and (select (p ->> 'classificacao_id') = current_setting('teste.cl2') from jsonb_array_elements(lin_catalogo() -> 'produtos') p where p ->> 'id' = current_setting('teste.pcl')),
  'linum 2.30: Estoque lê as classificações e a do produto pelo catálogo');
select lin_produto_salvar(jsonb_build_object('id', current_setting('teste.pcl'), 'referencia', 'CL01', 'descricao', 'Vestido classificado', 'preco_venda', '110', 'classificacao_id', ''));
select pg_temp.erro2($$insert into lin_classificacoes (grupo, tipo_peca, material, ncm, ordem) values ('x','y','z','12345678', 9999)$$, 'permission denied', 'linum 2.30: a tela não altera a tabela de classificações');
reset role;
select pg_temp.ok((select classificacao_id is null from lin_produtos where id = current_setting('teste.pcl')::uuid)
  and exists (select 1 from auditoria where acao = 'linum_produto_alterado' and detalhes -> 'depois' ? 'classificacao_id' and detalhes ->> 'produto_id' = current_setting('teste.pcl')),
  'linum 2.30: vazio = sem classificação, com antes/depois na auditoria');
update lin_classificacoes set ativo = false where ordem = 541;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2($$select lin_produto_salvar(jsonb_build_object('id', current_setting('teste.pcl'), 'referencia', 'CL01', 'descricao', 'Vestido classificado', 'preco_venda', '110',
  'classificacao_id', (select id from lin_classificacoes where ordem = 541)))$$, 'desativada', 'linum 2.30: classificação desativada é recusada');
reset role;
set role anon;
reset request.jwt.claim.sub;
select pg_temp.erro2($$select count(*) from lin_classificacoes$$, 'permission denied', 'linum 2.30: sem login não lê as classificações');
reset role;
-- linum 2.32: a Dona edita a tabela de classificações
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select set_config('teste.clnova', lin_classificacao_salvar('{"grupo":"Acessórios","tipo_peca":"Chapéu","material":"Linho","ncm":"6505.00.90","observacao":"conferir com o contador"}')::text, false);
select pg_temp.ok((select ncm = '65050090' and ordem = 542 and ativo and cest is null from lin_classificacoes where id = current_setting('teste.clnova')::uuid),
  'linum 2.32: Dona cria classificação (NCM com pontos vira 8 dígitos, entra no fim do grupo)');
select pg_temp.erro2($$select lin_classificacao_salvar('{"grupo":"Acessórios","tipo_peca":"Chapéu","material":"linho","ncm":"65050090"}')$$, 'Já existe', 'linum 2.32: classificação repetida no grupo recusada');
select pg_temp.erro2($$select lin_classificacao_salvar('{"grupo":"Acessórios","tipo_peca":"Lenço","material":"Linho","ncm":"6214"}')$$, '8 dígitos', 'linum 2.32: NCM incompleto recusado');
select pg_temp.erro2($$select lin_classificacao_salvar(jsonb_build_object('id', current_setting('teste.clnova'), 'cest', '123'))$$, '7 dígitos', 'linum 2.32: CEST errado recusado');
select lin_classificacao_salvar(jsonb_build_object('id', current_setting('teste.clnova'), 'cest', '28.040.00', 'ativo', false));
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- papel Estoque
select pg_temp.erro2($$select lin_classificacao_salvar('{"grupo":"X","tipo_peca":"Y","material":"Z","ncm":"12345678"}')$$, 'Somente o Dono', 'linum 2.32: Estoque não altera a tabela');
reset role;
select pg_temp.ok((select cest = '2804000' and not ativo and ncm = '65050090' and tipo_peca = 'Chapéu' from lin_classificacoes where id = current_setting('teste.clnova')::uuid)
  and exists (select 1 from auditoria where acao = 'linum_classificacao_criada' and detalhes ->> 'classificacao_id' = current_setting('teste.clnova'))
  and exists (select 1 from auditoria where acao = 'linum_classificacao_alterada' and detalhes -> 'depois' ? 'cest' and detalhes -> 'depois' ? 'ativo' and not (detalhes -> 'depois' ? 'ncm')),
  'linum 2.32: edição mantém o que não veio; auditoria com só o que mudou');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
reset role;

-- linum 2.33: transferência com aceite (sai na hora, entra só quando a outra loja confere e recebe)
reset role;
insert into app_acessos values ('00000000-0000-0000-0000-00000000000c', 'linum') on conflict do nothing;
insert into lin_membros (user_id, papel, loja_id) values ('00000000-0000-0000-0000-00000000000c', 'vendedora', (select v from lin_ids where k = 'gav'))
  on conflict (user_id) do update set papel = 'vendedora', horario = null, horario_extra_ate = null;
insert into lin_estoque (variante_id, loja_id, quantidade) values ('20000000-0000-0000-0000-000000000003', (select v from lin_ids where k = 'gav'), 10),
  ('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), 4)
  on conflict (variante_id, loja_id) do update set quantidade = excluded.quantidade;
delete from lin_estoque where loja_id = (select v from lin_ids where k = 'ipa') and variante_id in ('20000000-0000-0000-0000-000000000003', '20000000-0000-0000-0000-000000000001');
create temp table lin_tf (k text primary key, v bigint); grant all on lin_tf to authenticated;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora envia
insert into lin_tf values ('t1', lin_transferencia_enviar(jsonb_build_object('origem', (select v from lin_ids where k = 'gav'), 'destino', (select v from lin_ids where k = 'ipa'),
  'observacao', 'cliente vai buscar em Ipanema', 'itens', jsonb_build_array(
    jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 2),
    jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1),
    jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 2)))));
reset role;
select pg_temp.ok((select quantidade = 7 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000003' and loja_id = (select v from lin_ids where k = 'gav'))
  and not exists (select 1 from lin_estoque where loja_id = (select v from lin_ids where k = 'ipa') and variante_id = '20000000-0000-0000-0000-000000000003' and quantidade > 0)
  and (select situacao = 'em_transito' and enviado_por = '00000000-0000-0000-0000-00000000000c' from lin_transferencias where id = (select v from lin_tf where k = 't1'))
  and (select count(*) = 2 and sum(quantidade) = 5 from lin_transferencia_itens where transferencia_id = (select v from lin_tf where k = 't1'))
  and (select count(*) = 2 from lin_movimentos where tipo = 'transf_envio' and transferencia_id = (select v from lin_tf where k = 't1')),
  'linum 2.33: vendedora envia; sai da origem, fica em trânsito e não entra no destino (variação repetida soma)');
select pg_temp.ok(exists (select 1 from auditoria where acao = 'linum_transferencia_enviada' and (detalhes ->> 'pecas')::int = 5 and detalhes ->> 'loja_destino' = 'Ipanema'
  and jsonb_array_length(detalhes -> 'itens') = 2), 'linum 2.33: envio na auditoria com as peças');
set role authenticated;
select pg_temp.erro2($$select lin_transferencia_enviar(jsonb_build_object('origem', (select v from lin_ids where k = 'gav'), 'destino', (select v from lin_ids where k = 'ipa'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 8))))$$, 'Estoque insuficiente', 'linum 2.33: não envia mais do que a origem tem');
select pg_temp.erro2($$select lin_transferencia_enviar(jsonb_build_object('origem', (select v from lin_ids where k = 'gav'), 'destino', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1))))$$, 'diferentes', 'linum 2.33: mesma loja recusada');
select pg_temp.erro2($$select lin_transferencia_enviar(jsonb_build_object('origem', (select v from lin_ids where k = 'gav'), 'destino', (select v from lin_ids where k = 'ipa'), 'itens', '[]'::jsonb))$$,
  'Escolha as peças', 'linum 2.33: sem peças recusado');
select pg_temp.erro2($$update lin_transferencias set situacao = 'recebida'$$, 'permission denied', 'linum 2.33: a tela não altera a transferência direto');
select pg_temp.erro2($$insert into lin_transferencias (origem_id, destino_id) values ((select v from lin_ids where k = 'gav'), (select v from lin_ids where k = 'ipa'))$$, 'permission denied', 'linum 2.33: a tela não cria transferência direto');
-- falta sem motivo é recusada e nada entra
select pg_temp.erro2(format($$select lin_transferencia_receber(%s, (select jsonb_agg(jsonb_build_object('id', id, 'recebida', 0)) from lin_transferencia_itens where transferencia_id = %s), '')$$,
  (select v from lin_tf where k = 't1'), (select v from lin_tf where k = 't1')), 'escreva o motivo', 'linum 2.33: chegou menos sem motivo é recusado');
select pg_temp.erro2(format($$select lin_transferencia_receber(%s, (select jsonb_agg(jsonb_build_object('id', id, 'recebida', quantidade + 1)) from lin_transferencia_itens where transferencia_id = %s), 'x')$$,
  (select v from lin_tf where k = 't1'), (select v from lin_tf where k = 't1')), 'deve ser de 0 a', 'linum 2.33: não recebe mais do que foi enviado');
select pg_temp.erro2(format($$select lin_transferencia_receber(%s, '[]'::jsonb, '')$$, (select v from lin_tf where k = 't1')), 'Confira todas as peças', 'linum 2.33: tem de conferir todas as peças');
-- Estoque recebe todas
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok(lin_transferencia_receber((select v from lin_tf where k = 't1')) = 'recebida', 'linum 2.33: Estoque confirma "recebi todas"');
reset role;
select pg_temp.ok((select quantidade = 3 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000003' and loja_id = (select v from lin_ids where k = 'ipa'))
  and (select quantidade = 2 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000001' and loja_id = (select v from lin_ids where k = 'ipa'))
  and (select bool_and(recebida = quantidade) from lin_transferencia_itens where transferencia_id = (select v from lin_tf where k = 't1'))
  and (select recebido_por = '00000000-0000-0000-0000-00000000000d' and recebido_em is not null from lin_transferencias where id = (select v from lin_tf where k = 't1'))
  and (select count(*) = 2 from lin_movimentos where tipo = 'transf_recebida' and transferencia_id = (select v from lin_tf where k = 't1')),
  'linum 2.33: ao receber as peças entram no destino');
select pg_temp.ok(exists (select 1 from auditoria where acao = 'linum_transferencia_recebida' and (detalhes ->> 'pecas_recebidas')::int = 5 and (detalhes ->> 'pecas_faltando')::int = 0),
  'linum 2.33: recebimento na auditoria');
select pg_temp.erro2($$update lin_transferencias set observacao = 'x' where situacao = 'recebida'$$, 'encerrada', 'linum 2.33: transferência recebida não muda (nem fora da tela)');
select pg_temp.erro2($$delete from lin_transferencia_itens$$, 'não podem ser apagadas', 'linum 2.33: nada se apaga');
set role authenticated;
select pg_temp.erro2(format('select lin_transferencia_receber(%s)', (select v from lin_tf where k = 't1')), 'não está em trânsito', 'linum 2.33: não recebe duas vezes');
-- recebimento com falta: entra só o que chegou
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dona envia de Ipanema para a Gávea
insert into lin_tf values ('t2', lin_transferencia_enviar(jsonb_build_object('origem', (select v from lin_ids where k = 'ipa'), 'destino', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 3)))));
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora recebe
select pg_temp.ok(lin_transferencia_receber((select v from lin_tf where k = 't2'),
  (select jsonb_agg(jsonb_build_object('id', id, 'recebida', 2)) from lin_transferencia_itens where transferencia_id = (select v from lin_tf where k = 't2')),
  'uma peça não veio na sacola') = 'recebida_com_falta', 'linum 2.33: vendedora recebe com falta e motivo');
reset role;
select pg_temp.ok((select quantidade = 9 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000003' and loja_id = (select v from lin_ids where k = 'gav'))
  and (select quantidade = 0 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000003' and loja_id = (select v from lin_ids where k = 'ipa'))
  and (select recebimento_obs = 'uma peça não veio na sacola' from lin_transferencias where id = (select v from lin_tf where k = 't2'))
  and exists (select 1 from auditoria where acao = 'linum_transferencia_recebida' and (detalhes ->> 'pecas_faltando')::int = 1),
  'linum 2.33: só o que chegou entra; a falta fica registrada');
-- cancelamento: volta para a origem; só quem enviou, Dono ou Estoque
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
insert into lin_tf values ('t3', lin_transferencia_enviar(jsonb_build_object('origem', (select v from lin_ids where k = 'gav'), 'destino', (select v from lin_ids where k = 'ipa'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1)))));
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2(format($$select lin_transferencia_cancelar(%s, 'desisti da troca')$$, (select v from lin_tf where k = 't3')), 'Só quem enviou', 'linum 2.33: vendedora não cancela o envio de outra pessoa');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2(format($$select lin_transferencia_cancelar(%s, 'x')$$, (select v from lin_tf where k = 't3')), 'motivo', 'linum 2.33: cancelar exige motivo');
select lin_transferencia_cancelar((select v from lin_tf where k = 't3'), 'cliente desistiu');
select pg_temp.erro2(format($$select lin_transferencia_receber(%s)$$, (select v from lin_tf where k = 't3')), 'não está em trânsito', 'linum 2.33: cancelada não se recebe');
reset role;
select pg_temp.ok((select quantidade = 2 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000001' and loja_id = (select v from lin_ids where k = 'gav'))
  and (select situacao = 'cancelada' and cancelamento_motivo = 'cliente desistiu' from lin_transferencias where id = (select v from lin_tf where k = 't3'))
  and exists (select 1 from lin_movimentos where tipo = 'transf_retorno' and transferencia_id = (select v from lin_tf where k = 't3'))
  and exists (select 1 from auditoria where acao = 'linum_transferencia_cancelada' and detalhes ->> 'motivo' = 'cliente desistiu'),
  'linum 2.33: cancelar devolve à origem, com movimento e auditoria');
-- a vendedora vê as transferências (para receber), sem preço; login sem papel não vê
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 3 from lin_transferencias) and (select count(*) = 4 from lin_transferencia_itens), 'linum 2.33: a equipe vê todas as transferências');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';
select pg_temp.ok((select count(*) = 0 from lin_transferencias), 'linum 2.33: login sem papel não vê transferências');
select pg_temp.erro2($$select lin_transferencia_enviar('{}')$$, 'não tem acesso', 'linum 2.33: login sem papel não envia');
reset role;

-- linum 2.38: beneficiamento (sai da loja; volta igual, como outra variação/peça especial ou perdida)
reset role;
insert into lin_estoque (variante_id, loja_id, quantidade) values ('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), 6)
  on conflict (variante_id, loja_id) do update set quantidade = excluded.quantidade;
delete from lin_estoque where loja_id = (select v from lin_ids where k = 'ipa') and variante_id = '20000000-0000-0000-0000-000000000001';
create temp table lin_bf (k text primary key, v bigint); grant all on lin_bf to authenticated;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
select pg_temp.erro2($$select lin_beneficiamento_enviar('{}')$$, 'Somente o Dono ou o Estoque', 'linum 2.38: vendedora não envia para o beneficiamento');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque
select pg_temp.erro2($$select lin_beneficiamento_enviar(jsonb_build_object('loja', (select v from lin_ids where k = 'gav'), 'beneficiador', 'Ateliê Flor', 'servico', 'bordado',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 3, 'valor_unitario', 40))))$$,
  'não registra valores', 'linum 2.38: Estoque não informa o valor pago');
select pg_temp.erro2($$select lin_beneficiamento_enviar(jsonb_build_object('loja', (select v from lin_ids where k = 'gav'), 'beneficiador', 'Ateliê Flor', 'servico', 'bordado',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 7))))$$,
  'Estoque insuficiente', 'linum 2.38: não envia mais que o estoque');
select pg_temp.erro2($$select lin_beneficiamento_enviar(jsonb_build_object('loja', (select v from lin_ids where k = 'gav'), 'beneficiador', 'Ateliê Flor', 'servico', '',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1))))$$,
  'Informe o serviço', 'linum 2.38: serviço obrigatório');
insert into lin_bf values ('b1', lin_beneficiamento_enviar(jsonb_build_object('loja', (select v from lin_ids where k = 'gav'), 'beneficiador', 'Ateliê Flor',
  'servico', 'bordado à mão', 'previsto', (now() at time zone 'America/Sao_Paulo')::date + 10, 'observacao', 'flores na barra',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 4)))));
reset role;
select pg_temp.ok((select quantidade = 2 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000001' and loja_id = (select v from lin_ids where k = 'gav'))
  and (select situacao = 'no_beneficiamento' and beneficiador = 'Ateliê Flor' from lin_beneficiamentos where id = (select v from lin_bf where k = 'b1'))
  and exists (select 1 from lin_movimentos where tipo = 'benef_envio' and quantidade = 4 and beneficiamento_id = (select v from lin_bf where k = 'b1'))
  and exists (select 1 from auditoria where acao = 'linum_beneficiamento_enviado' and (detalhes ->> 'pecas')::int = 4 and detalhes ->> 'servico' = 'bordado à mão'),
  'linum 2.38: envio tira da loja na hora, com movimento e auditoria');
set role authenticated;
-- valor pago: só Dono (ou Valores da produção)
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.erro2(format($$select lin_beneficiamento_valores(%s, '[]')$$, (select v from lin_bf where k = 'b1')), 'não registra valores', 'linum 2.38: Estoque não grava valor');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono
select lin_beneficiamento_valores((select v from lin_bf where k = 'b1'),
  (select jsonb_agg(jsonb_build_object('item_id', id, 'valor_unitario', 45.5)) from lin_benef_itens where beneficiamento_id = (select v from lin_bf where k = 'b1')));
select pg_temp.ok((select count(*) = 1 and min(valor_unitario) = 45.50 from lin_benef_valores), 'linum 2.38: Dono registra e lê o valor por peça');
select set_config('teste.bord', lin_variante_salvar('{"produto_id":"10000000-0000-0000-0000-000000000001","cor":"Azul","tamanho":"P","edicao":"Bordada","preco_venda":"690"}')::text, false);
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok((select count(*) = 0 from lin_benef_valores) and (select count(*) = 1 from lin_beneficiamentos), 'linum 2.38: Estoque vê o envio, mas não o valor');
-- retorno
select pg_temp.erro2(format($$select lin_beneficiamento_retorno(%s, jsonb_build_object('itens', jsonb_build_array(jsonb_build_object('item_id', %s, 'resultado', 'outra', 'quantidade', 1,
  'variante_id', '20000000-0000-0000-0000-000000000003'))))$$, (select v from lin_bf where k = 'b1'), (select id from lin_benef_itens where beneficiamento_id = (select v from lin_bf where k = 'b1'))),
  'mesma peça', 'linum 2.38: não volta como variação de outra peça');
select pg_temp.erro2(format($$select lin_beneficiamento_retorno(%s, jsonb_build_object('itens', jsonb_build_array(jsonb_build_object('item_id', %s, 'resultado', 'perda', 'quantidade', 1))))$$,
  (select v from lin_bf where k = 'b1'), (select id from lin_benef_itens where beneficiamento_id = (select v from lin_bf where k = 'b1'))),
  'motivo da perda', 'linum 2.38: perda exige motivo');
select pg_temp.erro2(format($$select lin_beneficiamento_retorno(%s, jsonb_build_object('itens', jsonb_build_array(jsonb_build_object('item_id', %s, 'resultado', 'igual', 'quantidade', 5))))$$,
  (select v from lin_bf where k = 'b1'), (select id from lin_benef_itens where beneficiamento_id = (select v from lin_bf where k = 'b1'))),
  'ainda estão no beneficiamento', 'linum 2.38: não volta mais do que foi');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2(format($$select lin_beneficiamento_retorno(%s, '{}')$$, (select v from lin_bf where k = 'b1')), 'Somente o Dono ou o Estoque', 'linum 2.38: vendedora não registra o retorno');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok(lin_beneficiamento_retorno((select v from lin_bf where k = 'b1'), jsonb_build_object('loja', (select v from lin_ids where k = 'ipa'), 'itens', jsonb_build_array(
  jsonb_build_object('item_id', (select id from lin_benef_itens where beneficiamento_id = (select v from lin_bf where k = 'b1')), 'resultado', 'outra', 'quantidade', 2, 'variante_id', current_setting('teste.bord')),
  jsonb_build_object('item_id', (select id from lin_benef_itens where beneficiamento_id = (select v from lin_bf where k = 'b1')), 'resultado', 'igual', 'quantidade', 1)))) = 'no_beneficiamento',
  'linum 2.38: retorno parcial (2 bordadas + 1 igual) continua no beneficiamento');
reset role;
select pg_temp.ok((select quantidade = 2 from lin_estoque where variante_id = current_setting('teste.bord')::uuid and loja_id = (select v from lin_ids where k = 'ipa'))
  and (select quantidade = 1 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000001' and loja_id = (select v from lin_ids where k = 'ipa'))
  and (select voltaram = 3 and perdidas = 0 from lin_benef_itens where beneficiamento_id = (select v from lin_bf where k = 'b1'))
  and (select count(*) = 2 from lin_movimentos where tipo = 'benef_retorno' and beneficiamento_id = (select v from lin_bf where k = 'b1'))
  and exists (select 1 from lin_movimentos where tipo = 'benef_retorno' and variante_id = current_setting('teste.bord')::uuid and observacao like '%era Vestido Mar Azul P%')
  and exists (select 1 from auditoria where acao = 'linum_beneficiamento_retorno' and (detalhes ->> 'voltaram')::int = 3 and detalhes ->> 'loja_retorno' = 'Ipanema'),
  'linum 2.38: peças entram na loja escolhida, a bordada como peça especial');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok(lin_beneficiamento_retorno((select v from lin_bf where k = 'b1'), jsonb_build_object('itens', jsonb_build_array(
  jsonb_build_object('item_id', (select id from lin_benef_itens where beneficiamento_id = (select v from lin_bf where k = 'b1')), 'resultado', 'perda', 'quantidade', 1, 'motivo', 'manchou no bordado')))) = 'concluido',
  'linum 2.38: com a perda registrada, o beneficiamento é concluído');
select pg_temp.erro2(format($$select lin_beneficiamento_retorno(%s, '{"itens":[{}]}')$$, (select v from lin_bf where k = 'b1')), 'já foi concluído', 'linum 2.38: concluído não recebe mais retorno');
select pg_temp.erro2($$update lin_beneficiamentos set observacao = 'x'$$, 'permission denied', 'linum 2.38: a tela não altera o beneficiamento direto');
select pg_temp.erro2($$insert into lin_benef_valores (item_id, valor_unitario) values (1, 1)$$, 'permission denied', 'linum 2.38: a tela não grava valor direto');
reset role;
select pg_temp.erro2($$delete from lin_benef_retornos$$, 'não podem ser alterados', 'linum 2.38: retornos não se apagam');
select pg_temp.erro2($$update lin_beneficiamentos set observacao = 'x'$$, 'já foi concluído', 'linum 2.38: concluído não muda (nem fora da tela)');
select pg_temp.ok((select situacao = 'concluido' and concluido_em is not null from lin_beneficiamentos where id = (select v from lin_bf where k = 'b1'))
  and (select count(*) = 3 from lin_benef_retornos) and (select perdidas = 1 from lin_benef_itens where beneficiamento_id = (select v from lin_bf where k = 'b1'))
  and exists (select 1 from auditoria where acao = 'linum_beneficiamento_valor')
  and not exists (select 1 from auditoria where acao = 'linum_beneficiamento_retorno' and detalhes::text like '%45.5%'),
  'linum 2.38: perda registrada, valor auditado à parte');
-- 2.42: só Dono e Estoque leem o beneficiamento; a equipe vê só o resumo da marca no Estoque
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora (mesmo com "Valores da produção")
select pg_temp.ok((select count(*) = 0 from lin_beneficiamentos) and (select count(*) = 0 from lin_benef_itens)
  and (select count(*) = 0 from lin_benef_retornos) and (select count(*) = 0 from lin_benef_valores),
  'linum 2.42: a vendedora não lê o beneficiamento (nem o valor)');
select pg_temp.erro2($$select lin_beneficiamento_editar(1, null, 'x')$$, 'Somente o Dono ou o Estoque', 'linum 2.42: vendedora não edita a previsão');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque (sem Valores)
select pg_temp.ok((select count(*) = 1 from lin_beneficiamentos) and (select count(*) = 3 from lin_benef_retornos) and (select count(*) = 0 from lin_benef_valores),
  'linum 2.42: Estoque lê o beneficiamento, sem valor');
reset role;
insert into lin_estoque (variante_id, loja_id, quantidade) values ('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'gav'), 5)
  on conflict (variante_id, loja_id) do update set quantidade = excluded.quantidade;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
insert into lin_bf values ('b2', lin_beneficiamento_enviar(jsonb_build_object('loja', (select v from lin_ids where k = 'gav'), 'beneficiador', 'Tigre',
  'servico', 'tingimento', 'vai_virar', 'Peça especial azul-marinho', 'previsto', (now() at time zone 'America/Sao_Paulo')::date + 20,
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 3)))));
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select jsonb_array_length(lin_benef_no_estoque()) = 1)
  and (select e ->> 'variante_id' = '20000000-0000-0000-0000-000000000002' and (e ->> 'pecas')::int = 3 and e ->> 'loja_id' = (select v from lin_ids where k = 'gav')::text
        and e -> 'itens' -> 0 ->> 'vai_virar' = 'Peça especial azul-marinho' and e -> 'itens' -> 0 ->> 'servico' = 'tingimento'
        and not (e -> 'itens' -> 0 ? 'beneficiador') from jsonb_array_elements(lin_benef_no_estoque()) e),
  'linum 2.42: a vendedora vê o resumo (peças fora, serviço, vai virar, previsão; sem o beneficiador), só do que está fora');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.erro2(format($$select lin_beneficiamento_editar(%s, '2020-01-01', 'x')$$, (select v from lin_bf where k = 'b2')), 'antes de hoje', 'linum 2.42: previsão no passado recusada');
select pg_temp.erro2(format($$select lin_beneficiamento_editar(%s, null, 'x')$$, (select v from lin_bf where k = 'b1')), 'já foi concluído', 'linum 2.42: concluído não muda a previsão');
select lin_beneficiamento_editar((select v from lin_bf where k = 'b2'), (now() at time zone 'America/Sao_Paulo')::date + 30, 'Peça especial Tingida Marinho');
reset role;
select pg_temp.ok((select vai_virar = 'Peça especial Tingida Marinho' and previsto = (now() at time zone 'America/Sao_Paulo')::date + 30 from lin_beneficiamentos where id = (select v from lin_bf where k = 'b2'))
  and exists (select 1 from auditoria where acao = 'linum_beneficiamento_enviado' and detalhes ->> 'vai_virar' = 'Peça especial azul-marinho')
  and exists (select 1 from auditoria where acao = 'linum_beneficiamento_editado' and detalhes -> 'antes' ->> 'vai_virar' = 'Peça especial azul-marinho'
                and detalhes -> 'depois' ->> 'vai_virar' = 'Peça especial Tingida Marinho'),
  'linum 2.42: "vai virar" no envio e na edição, com auditoria do antes e depois');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';
select pg_temp.ok((select count(*) = 0 from lin_beneficiamentos), 'linum 2.38: login sem papel não vê o beneficiamento');
reset role;

-- linum 2.44: brinde / presente / divulgação (sai do estoque sem ser venda; custo só o Dono vê)
reset role;
insert into lin_estoque (variante_id, loja_id, quantidade) values ('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), 5)
  on conflict (variante_id, loja_id) do update set quantidade = excluded.quantidade;
create temp table lin_br (k text primary key, v bigint); grant all on lin_br to authenticated;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
select pg_temp.erro2($$select lin_brinde_registrar('{}')$$, 'Somente o Dono ou o Estoque', 'linum 2.44: vendedora não registra brinde');
select pg_temp.erro2($$select lin_brindes_ler(null, null)$$, 'Somente o Dono ou o Estoque', 'linum 2.44: vendedora não vê os brindes');
select pg_temp.erro2($$select * from lin_brindes$$, 'permission denied', 'linum 2.44: a tabela não é lida direto pela tela');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque
select pg_temp.erro2($$select lin_brinde_registrar(jsonb_build_object('loja', (select v from lin_ids where k = 'gav'), 'motivo', 'presente', 'destinatario', 'Ana',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 6))))$$, 'Estoque insuficiente', 'linum 2.44: não dá mais que o estoque');
select pg_temp.erro2($$select lin_brinde_registrar(jsonb_build_object('loja', (select v from lin_ids where k = 'gav'), 'motivo', 'presente', 'destinatario', '',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1))))$$, 'para quem foi', 'linum 2.44: para quem é obrigatório');
select pg_temp.erro2($$select lin_brinde_registrar(jsonb_build_object('loja', (select v from lin_ids where k = 'gav'), 'motivo', 'outro', 'destinatario', 'Ana',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1))))$$, 'escreva na observação', 'linum 2.44: "Outro" exige observação');
select pg_temp.erro2($$select lin_brinde_registrar(jsonb_build_object('loja', (select v from lin_ids where k = 'gav'), 'motivo', 'presente', 'destinatario', 'Ana', 'data', '2099-01-01',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1))))$$, 'depois de hoje', 'linum 2.44: data futura recusada');
insert into lin_br values ('b1', lin_brinde_registrar(jsonb_build_object('loja', (select v from lin_ids where k = 'gav'), 'motivo', 'presente',
  'cliente_id', (select v from lin_vd where k = 'cli'), 'observacao', 'aniversário',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 2)))));
select pg_temp.ok((select jsonb_array_length(lin_brindes_ler(null, null)) = 1)
  and (select (lin_brindes_ler(null, null) -> 0 ->> 'destinatario') = 'Eglacy Rocha')
  and not ((lin_brindes_ler(null, null) -> 0 -> 'itens' -> 0) ? 'custo_unitario')
  and (select (lin_brindes_ler(null, null) -> 0 -> 'itens' -> 0 ->> 'quantidade')::int = 2),
  'linum 2.44: Estoque registra e vê o brinde, sem o custo; sem nome, vale o da cliente');
select pg_temp.erro2(format($$select lin_brinde_cancelar(%s, 'registro errado')$$, (select v from lin_br where k = 'b1')), 'Só o Dono', 'linum 2.44: Estoque não cancela');
reset role;
select pg_temp.ok((select quantidade = 3 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000001' and loja_id = (select v from lin_ids where k = 'gav'))
  and exists (select 1 from lin_movimentos where tipo = 'brinde' and quantidade = 2 and brinde_id = (select v from lin_br where k = 'b1') and observacao like 'Presente nº % para Eglacy Rocha · aniversário')
  and (select custo_unitario is not null and preco_venda is not null from lin_brinde_itens where brinde_id = (select v from lin_br where k = 'b1'))
  and exists (select 1 from lin_contatos where cliente_id = (select v from lin_vd where k = 'cli')::uuid and texto like 'Ganhou um presente (nº %): 2× Vestido Mar%')
  and not exists (select 1 from lin_vendas where criado_em > now() - interval '1 minute' and observacao like '%presente%')
  and exists (select 1 from auditoria where acao = 'linum_brinde_registrado' and (detalhes ->> 'pecas')::int = 2 and detalhes ->> 'motivo' = 'Presente'
                and not (detalhes -> 'itens' -> 0 ? 'custo_unitario')),
  'linum 2.44: peças saem da loja (movimento brinde), custo copiado, histórico da cliente e auditoria (sem custo para o Estoque)');
select pg_temp.erro2(format($$update lin_brinde_itens set quantidade = 1 where brinde_id = %s$$, (select v from lin_br where k = 'b1')), 'não podem ser alteradas', 'linum 2.44: peças do brinde não mudam');
select pg_temp.erro2(format($$delete from lin_brindes where id = %s$$, (select v from lin_br where k = 'b1')), 'não podem ser apagados', 'linum 2.44: brinde não se apaga');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono
select pg_temp.ok((select (lin_brindes_ler(null, null) -> 0 -> 'itens' -> 0) ? 'custo_unitario'), 'linum 2.44: o Dono vê o custo');
select pg_temp.erro2(format($$select lin_brinde_cancelar(%s, 'x')$$, (select v from lin_br where k = 'b1')), 'motivo do cancelamento', 'linum 2.44: cancelar exige motivo');
select lin_brinde_cancelar((select v from lin_br where k = 'b1'), 'registrado na loja errada');
select pg_temp.erro2(format($$select lin_brinde_cancelar(%s, 'de novo, outra vez')$$, (select v from lin_br where k = 'b1')), 'já foi cancelado', 'linum 2.44: não cancela duas vezes');
reset role;
select pg_temp.ok((select quantidade = 5 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000001' and loja_id = (select v from lin_ids where k = 'gav'))
  and exists (select 1 from lin_movimentos where tipo = 'brinde_cancelado' and quantidade = 2 and brinde_id = (select v from lin_br where k = 'b1'))
  and (select cancelamento_motivo = 'registrado na loja errada' from lin_brindes where id = (select v from lin_br where k = 'b1'))
  and exists (select 1 from auditoria where acao = 'linum_brinde_cancelado' and detalhes ->> 'motivo_cancelamento' = 'registrado na loja errada'),
  'linum 2.44: cancelar devolve as peças à loja, com movimento e auditoria');

-- linum 2.46: malinha (condicional) e reserva — peças com a cliente; volta: devolveu (estoque) ou comprou (venda)
reset role;
insert into lin_estoque (variante_id, loja_id, quantidade) values ('20000000-0000-0000-0000-000000000001', (select v from lin_ids where k = 'gav'), 6)
  on conflict (variante_id, loja_id) do update set quantidade = excluded.quantidade;
insert into lin_estoque (variante_id, loja_id, quantidade) values ('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'gav'), 3)
  on conflict (variante_id, loja_id) do update set quantidade = excluded.quantidade;
create temp table lin_cd (k text primary key, v bigint); grant all on lin_cd to authenticated;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';   -- sem papel
select pg_temp.erro2($$select lin_condicional_criar('{}')$$, 'não tem acesso', 'linum 2.46: login sem papel não monta malinha');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
select pg_temp.erro2($$select lin_condicional_criar(jsonb_build_object('tipo', 'malinha', 'loja', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1))))$$, 'cadastrada', 'linum 2.46: malinha exige a cliente cadastrada');
select pg_temp.erro2($$select lin_condicional_criar(jsonb_build_object('tipo', 'malinha', 'loja', (select v from lin_ids where k = 'gav'), 'cliente_id', (select v from lin_vd where k = 'cli'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 7))))$$, 'Estoque insuficiente', 'linum 2.46: não leva mais que o estoque');
select pg_temp.erro2($$select lin_condicional_criar(jsonb_build_object('tipo', 'reserva', 'loja', (select v from lin_ids where k = 'gav'), 'cliente_id', (select v from lin_vd where k = 'cli'), 'prazo', '2020-01-01',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1))))$$, 'antes de hoje', 'linum 2.46: prazo no passado recusado');
insert into lin_cd values ('m1', lin_condicional_criar(jsonb_build_object('tipo', 'malinha', 'loja', (select v from lin_ids where k = 'gav'), 'cliente_id', (select v from lin_vd where k = 'cli'),
  'observacao', 'evento sábado', 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 3)))));
select pg_temp.ok((select (x -> 0 ->> 'pecas')::int = 3 and x -> 0 -> 'itens' -> 0 ->> 'cliente' = 'Eglacy' and x -> 0 -> 'itens' -> 0 ->> 'tipo' = 'malinha'
    from (select lin_cond_no_estoque() x) y),
  'linum 2.46: a equipe vê no Estoque as peças com a cliente (primeiro nome, tipo, prazo)');
reset role;
select pg_temp.ok((select quantidade = 3 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000001' and loja_id = (select v from lin_ids where k = 'gav'))
  and (select prazo = (now() at time zone 'America/Sao_Paulo')::date + 3 and responsavel_id = '00000000-0000-0000-0000-00000000000c' from lin_condicionais where id = (select v from lin_cd where k = 'm1'))
  and exists (select 1 from lin_movimentos where tipo = 'cond_saida' and quantidade = 3 and condicional_id = (select v from lin_cd where k = 'm1') and observacao like 'Malinha nº % para Eglacy Rocha (até %)')
  and exists (select 1 from lin_contatos where cliente_id = (select v from lin_vd where k = 'cli')::uuid and texto like 'Levou malinha nº %: 3× Vestido Mar Azul P (devolver até %) · evento sábado')
  and exists (select 1 from auditoria where acao = 'linum_malinha_enviada' and (detalhes ->> 'pecas')::int = 3),
  'linum 2.46: malinha tira da loja na hora, prazo padrão de 3 dias, histórico da cliente e auditoria');
set role authenticated;
-- outra pessoa (Estoque) registra a volta: 1 devolvida, 2 compradas → venda em nome de quem montou
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok(lin_condicional_devolver((select v from lin_cd where k = 'm1'),
  (select jsonb_agg(jsonb_build_object('item_id', id, 'quantidade', 1)) from lin_cond_itens where condicional_id = (select v from lin_cd where k = 'm1')), 'manchada não') = 'aberta',
  'linum 2.46: devolução parcial continua aberta');
select pg_temp.erro2(format($$select lin_condicional_devolver(%s, (select jsonb_agg(jsonb_build_object('item_id', id, 'quantidade', 3)) from lin_cond_itens where condicional_id = %s))$$,
  (select v from lin_cd where k = 'm1'), (select v from lin_cd where k = 'm1')), 'só 2 peça', 'linum 2.46: não devolve mais do que está com a cliente');
select pg_temp.erro2(format($$select lin_condicional_venda(%s, (select jsonb_agg(jsonb_build_object('item_id', id, 'quantidade', 2)) from lin_cond_itens where condicional_id = %s),
  jsonb_build_object('itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 100)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 100))))$$, (select v from lin_cd where k = 'm1'), (select v from lin_cd where k = 'm1')),
  'precisa ter as peças', 'linum 2.46: a venda tem de levar as peças compradas da malinha');
reset role;
select pg_temp.ok((select quantidade = 4 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000001' and loja_id = (select v from lin_ids where k = 'gav'))
  and (select quantidade = 3 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000002' and loja_id = (select v from lin_ids where k = 'gav'))
  and (select compradas = 0 and devolvidas = 1 from lin_cond_itens where condicional_id = (select v from lin_cd where k = 'm1')),
  'linum 2.46: venda recusada não muda nada (estoque e malinha como estavam)');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2($$select lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'vendedora_id', '00000000-0000-0000-0000-00000000000b',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 1, 'valor_unitario', 100)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 100))))$$, 'próprias vendas', 'linum 2.46: fora da malinha, a vendedora continua só com a própria venda (3.21: o Estoque pode digitar por outra)');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
insert into lin_cd values ('v1', lin_condicional_venda((select v from lin_cd where k = 'm1'),
  (select jsonb_agg(jsonb_build_object('item_id', id, 'quantidade', 2)) from lin_cond_itens where condicional_id = (select v from lin_cd where k = 'm1')),
  jsonb_build_object('data', (now() at time zone 'America/Sao_Paulo')::date, 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000001', 'quantidade', 2, 'valor_unitario', 400)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 800)))));
reset role;
select pg_temp.ok((select vendedora_id = '00000000-0000-0000-0000-00000000000c' and cliente_id = (select v from lin_vd where k = 'cli')::uuid and loja_id = (select v from lin_ids where k = 'gav')
       and valor_total = 800 and observacao like 'Malinha nº %' from lin_vendas where id = (select v from lin_cd where k = 'v1'))
  and (select situacao = 'concluida' from lin_condicionais where id = (select v from lin_cd where k = 'm1'))
  and (select compradas = 2 and devolvidas = 1 from lin_cond_itens where condicional_id = (select v from lin_cd where k = 'm1'))
  and (select quantidade = 4 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000001' and loja_id = (select v from lin_ids where k = 'gav'))
  and (select count(*) = 2 from lin_cond_baixas where condicional_id = (select v from lin_cd where k = 'm1'))
  and exists (select 1 from lin_cond_baixas where resultado = 'comprou' and venda_id = (select v from lin_cd where k = 'v1'))
  and exists (select 1 from lin_contatos where texto like 'Malinha nº % concluída: comprou 2 e devolveu 1 peça(s)')
  and exists (select 1 from auditoria where acao = 'linum_condicional_comprada' and (detalhes ->> 'venda')::bigint = (select v from lin_cd where k = 'v1'))
  and exists (select 1 from auditoria where acao = 'linum_condicional_devolvida' and detalhes ->> 'observacao' = 'manchada não'),
  'linum 2.46: comprou vira venda em nome de quem montou a malinha, da cliente e da loja; a malinha fica concluída');
select pg_temp.erro2(format($$update lin_cond_baixas set quantidade = 9 where condicional_id = %s$$, (select v from lin_cd where k = 'm1')), 'não pode ser alterada', 'linum 2.46: a volta não muda');
select pg_temp.erro2(format($$delete from lin_condicionais where id = %s$$, (select v from lin_cd where k = 'm1')), 'não podem ser apagadas', 'linum 2.46: malinha não se apaga');
set role authenticated;
-- reserva: prazo padrão 7 dias, mudar o prazo, desistiu de tudo
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2(format($$select lin_condicional_devolver(%s)$$, (select v from lin_cd where k = 'm1')), 'já foi concluída', 'linum 2.46: concluída não recebe volta');
insert into lin_cd values ('r1', lin_condicional_criar(jsonb_build_object('tipo', 'reserva', 'loja', (select v from lin_ids where k = 'gav'), 'cliente_id', (select v from lin_vd where k = 'cli'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1)))));
select pg_temp.erro2(format($$select lin_condicional_prazo(%s, '2020-01-01')$$, (select v from lin_cd where k = 'r1')), 'antes de hoje', 'linum 2.46: novo prazo no passado recusado');
select lin_condicional_prazo((select v from lin_cd where k = 'r1'), (now() at time zone 'America/Sao_Paulo')::date + 10);
select pg_temp.ok(lin_condicional_devolver((select v from lin_cd where k = 'r1')) = 'concluida', 'linum 2.46: "desistiu de tudo" (sem lista) devolve tudo e conclui');
reset role;
select pg_temp.ok((select quantidade = 3 from lin_estoque where variante_id = '20000000-0000-0000-0000-000000000002' and loja_id = (select v from lin_ids where k = 'gav'))
  and exists (select 1 from lin_contatos where texto like 'Reservou peças nº %(retirar até %)')
  and exists (select 1 from auditoria where acao = 'linum_reserva_criada')
  and exists (select 1 from auditoria where acao = 'linum_condicional_prazo' and (detalhes -> 'antes' ->> 'prazo')::date = (now() at time zone 'America/Sao_Paulo')::date + 7
                and (detalhes -> 'depois' ->> 'prazo')::date = (now() at time zone 'America/Sao_Paulo')::date + 10),
  'linum 2.46: reserva com prazo de 7 dias, prazo mudado com auditoria e peças de volta ao estoque');

-- linum 2.49: vídeos do produto (pasta do Google Drive) para mostrar à cliente
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
select pg_temp.erro2($$select lin_produto_video_salvar('10000000-0000-0000-0000-000000000001', 'https://drive.google.com/drive/folders/AbCdEfGhIjKlMnOp')$$,
  'Somente o Dono ou o Estoque', 'linum 2.49: vendedora não cadastra a pasta de vídeos');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque
select pg_temp.erro2($$select lin_produto_video_salvar('10000000-0000-0000-0000-000000000001', 'https://exemplo.com/pasta')$$, 'não reconhecido', 'linum 2.49: link que não é de pasta do Drive recusado');
select lin_produto_video_salvar('10000000-0000-0000-0000-000000000001', 'https://drive.google.com/drive/folders/AbCdEfGhIjKlMnOp?resourcekey=0-XyZ');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((lin_videos_produtos() ->> '10000000-0000-0000-0000-000000000001') like 'https://drive.google.com/drive/folders/AbCdEfGhIjKlMnOp%',
  'linum 2.49: a equipe vê quais produtos têm vídeos');
select pg_temp.erro2($$select * from _lin_video_pasta('00000000-0000-0000-0000-00000000000c', '10000000-0000-0000-0000-000000000001')$$, 'permission denied', 'linum 2.49: a tela não chama a função interna da pasta');
reset role;
select pg_temp.ok((select pasta_id = 'AbCdEfGhIjKlMnOp' and chave = '0-XyZ' from _lin_video_pasta('00000000-0000-0000-0000-00000000000c', '10000000-0000-0000-0000-000000000001'))
  and exists (select 1 from auditoria where acao = 'linum_produto_video' and detalhes -> 'depois' ->> 'video_pasta' like '%AbCdEfGhIjKlMnOp%'),
  'linum 2.49: a função dos vídeos acha a pasta para quem tem papel; auditoria da pasta');
select pg_temp.erro2($$select * from _lin_video_pasta('00000000-0000-0000-0000-00000000000e', '10000000-0000-0000-0000-000000000001')$$, 'não tem acesso', 'linum 2.49: login sem papel não lista os vídeos');
reset request.jwt.claim.sub;

-- linum 2.50: colocar ou trocar a cliente de uma venda já registrada
reset role;
insert into lin_clientes (nome) values ('Cliente Esquecida 250'), ('Cliente Certa 250');
insert into lin_vd select 'cl1', id::text from lin_clientes where nome = 'Cliente Esquecida 250';
insert into lin_vd select 'cl2', id::text from lin_clientes where nome = 'Cliente Certa 250';
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora vende sem cliente
insert into lin_vd values ('vsc', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 10)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 10))))::text);
select pg_temp.ok(exists (select 1 from lin_vendas_sem_cliente() where id = (select v from lin_vd where k = 'vsc')::bigint and pecas like '%VES01%'),
  'linum 2.50: vendedora vê a própria venda sem cliente');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque vê todas as vendas sem cliente (sem ler a tabela)
select pg_temp.ok(exists (select 1 from lin_vendas_sem_cliente() where id = (select v from lin_vd where k = 'vsc')::bigint)
  and not exists (select 1 from lin_vendas where id = (select v from lin_vd where k = 'vsc')::bigint),
  'linum 2.50: Estoque vê a venda sem cliente da vendedora pela lista, sem ler a venda');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';
select pg_temp.erro2($$select lin_venda_cliente((select v from lin_vd where k = 'vsc')::bigint, (select v from lin_vd where k = 'cl1')::uuid, '')$$, 'Somente o Dono, o Estoque ou quem fez a venda', 'linum 2.50: login sem papel não coloca a cliente');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select lin_venda_cliente((select v from lin_vd where k = 'vsc')::bigint, (select v from lin_vd where k = 'cl1')::uuid, '');
select pg_temp.erro2($$select lin_venda_cliente((select v from lin_vd where k = 'vsc')::bigint, (select v from lin_vd where k = 'cl1')::uuid, '')$$, 'já está com essa cliente', 'linum 2.50: mesma cliente recusada');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.erro2($$select lin_venda_cliente((select v from lin_vd where k = 'vsc')::bigint, (select v from lin_vd where k = 'cl2')::uuid, '')$$, 'escreva o motivo', 'linum 2.50: trocar a cliente exige motivo');
select lin_venda_cliente((select v from lin_vd where k = 'vsc')::bigint, (select v from lin_vd where k = 'cl2')::uuid, 'Era a irmã dela');
reset role;
select pg_temp.ok((select cliente_id = (select v from lin_vd where k = 'cl2')::uuid and valor_total = 10 from lin_vendas where id = (select v from lin_vd where k = 'vsc')::bigint)
  and (select situacao = 'cliente' from lin_clientes where id = (select v from lin_vd where k = 'cl2')::uuid)
  and exists (select 1 from lin_contatos where cliente_id = (select v from lin_vd where k = 'cl1')::uuid and resultado = 'comprou' and venda_id = (select v from lin_vd where k = 'vsc')::bigint)
  and exists (select 1 from lin_contatos where cliente_id = (select v from lin_vd where k = 'cl2')::uuid and resultado = 'comprou' and texto like '%colocada na venda depois%')
  and exists (select 1 from lin_contatos where cliente_id = (select v from lin_vd where k = 'cl1')::uuid and resultado = 'outro' and texto like '%não era desta cliente%Era a irmã dela')
  and not exists (select 1 from lin_vendas_sem_cliente() where id = (select v from lin_vd where k = 'vsc')::bigint)
  and (select count(*) = 2 from auditoria where acao = 'linum_venda_cliente_corrigida' and detalhes ->> 'venda_id' = (select v from lin_vd where k = 'vsc'))
  and exists (select 1 from auditoria where acao = 'linum_venda_cliente_corrigida' and detalhes -> 'antes' ->> 'cliente' = 'Cliente Esquecida 250' and detalhes ->> 'motivo' = 'Era a irmã dela'),
  'linum 2.50: cliente colocada e trocada; venda sem outra mudança; CRM das duas clientes e auditoria');
select pg_temp.erro2($$update lin_vendas set cliente_id = null where id = (select v from lin_vd where k = 'vsc')::bigint$$, 'Não pode ser alterada', 'linum 2.50: fora da função a cliente continua imutável');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_venda_cancelar((select v from lin_vd where k = 'vsc')::bigint, 'teste da cliente');
select pg_temp.erro2($$select lin_venda_cliente((select v from lin_vd where k = 'vsc')::bigint, (select v from lin_vd where k = 'cl1')::uuid, 'voltar a cliente')$$, 'cancelada', 'linum 2.50: venda cancelada não muda a cliente');
reset role;
reset request.jwt.claim.sub;

-- linum 2.54: CV do comprovante do cartão na venda
reset role;
insert into lin_estoque (variante_id, loja_id, quantidade) values ('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'gav'), 10)
  on conflict (variante_id, loja_id) do update set quantidade = lin_estoque.quantidade + 10;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
insert into lin_vd values ('cv0', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 10)), 'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito', 'valor', 10, 'parcelas', 1))))::text);
select pg_temp.ok((select pagamentos -> 0 ->> 'cv' = '' from lin_vendas where id = (select v from lin_vd where k = 'cv0')::bigint), 'linum 2.54: CV opcional (por enquanto): venda no cartão sem CV registra');
select pg_temp.erro2($$select lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 10)), 'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito', 'valor', 10, 'parcelas', 1, 'cv', '12'))))$$, 'CV do comprovante inválido', 'linum 2.54: CV curto demais recusado');
insert into lin_vd values ('cv1', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 10)), 'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito', 'valor', 10, 'parcelas', 1, 'cv', '0189435334'))))::text);
select pg_temp.ok((select pagamentos -> 0 ->> 'cv' = '189435334' and pagamentos -> 0 ->> 'forma' = 'credito' and valor_total = 10 from lin_vendas where id = (select v from lin_vd where k = 'cv1')::bigint),
  'linum 2.54: CV gravado no pagamento, sem os zeros à esquerda');
select pg_temp.erro2($$select lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 10)), 'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito', 'valor', 10, 'parcelas', 1, 'cv', '189435334'))))$$, 'já está na venda nº', 'linum 2.54: mesmo CV em outra venda recusado');
select pg_temp.erro2($$select lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 10)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'debito', 'valor', 5, 'cv', '555666777'), jsonb_build_object('forma', 'credito', 'valor', 5, 'cv', '555666777'))))$$, 'repetido nesta venda', 'linum 2.54: mesmo CV duas vezes na venda recusado');
insert into lin_vd values ('cv2', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 10)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 4, 'cv', '999'), jsonb_build_object('forma', 'debito', 'valor', 6, 'cv', '777888999'))))::text);
select pg_temp.ok((select not (pagamentos -> 0 ? 'cv') and pagamentos -> 1 ->> 'cv' = '777888999' from lin_vendas where id = (select v from lin_vd where k = 'cv2')::bigint),
  'linum 2.54: Pix sem CV; débito com o seu');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono lança boleta antiga sem CV
insert into lin_vd values ('cv3', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'data', ((now() at time zone 'America/Sao_Paulo')::date - 3)::text, 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 10)), 'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito', 'valor', 10, 'parcelas', 1))))::text);
select pg_temp.ok((select pagamentos -> 0 ->> 'cv' = '' from lin_vendas where id = (select v from lin_vd where k = 'cv3')::bigint), 'linum 2.54: boleta antiga do Dono pode ficar sem CV');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora não informa na venda do Dono
select pg_temp.erro2($$select lin_venda_comprovante((select v from lin_vd where k = 'cv3')::bigint, '["222333444"]')$$, 'Somente o Dono, o Estoque ou quem fez a venda', 'linum 2.54: vendedora não informa CV de venda de outra pessoa');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque informa
select pg_temp.erro2($$select lin_venda_comprovante((select v from lin_vd where k = 'cv3')::bigint, '["189435334"]')$$, 'já está na venda nº', 'linum 2.54: informar depois também confere repetição');
select lin_venda_comprovante((select v from lin_vd where k = 'cv3')::bigint, '["222333444"]');
select pg_temp.erro2($$select lin_venda_comprovante((select v from lin_vd where k = 'cv3')::bigint, '["222333445"]')$$, 'escreva o motivo', 'linum 2.54: corrigir CV já informado exige motivo');
select pg_temp.erro2($$select lin_venda_comprovante((select v from lin_vd where k = 'cv3')::bigint, '[""]')$$, 'Nenhum comprovante novo', 'linum 2.54: nada novo = recusado');
select lin_venda_comprovante((select v from lin_vd where k = 'cv3')::bigint, '["222333445"]', 'digitei um número errado');
reset role;
select pg_temp.ok((select pagamentos -> 0 ->> 'cv' = '222333445' and valor_total = 10 and (pagamentos -> 0 ->> 'valor')::numeric = 10 from lin_vendas where id = (select v from lin_vd where k = 'cv3')::bigint)
  and (select count(*) = 2 from auditoria where acao = 'linum_venda_comprovante' and detalhes ->> 'venda_id' = (select v from lin_vd where k = 'cv3'))
  and exists (select 1 from auditoria where acao = 'linum_venda_comprovante' and detalhes -> 'antes' ->> 'cv' = '["222333444"]' and detalhes ->> 'motivo' = 'digitei um número errado'),
  'linum 2.54: CV informado e corrigido; valores iguais; auditoria com antes/depois e motivo');
select pg_temp.erro2($$update lin_vendas set pagamentos = jsonb_build_array(jsonb_build_object('forma', 'credito', 'valor', 10, 'parcelas', 1, 'cv', '999999999')) where id = (select v from lin_vd where k = 'cv3')::bigint$$, 'Não pode ser alterada', 'linum 2.54: fora da função o CV continua imutável');
select pg_temp.erro2($$select set_config('lin.corrigir_cv', 'sim', false); update lin_vendas set pagamentos = jsonb_build_array(jsonb_build_object('forma', 'credito', 'valor', 9, 'parcelas', 1, 'cv', '222333445')) where id = (select v from lin_vd where k = 'cv3')::bigint$$, 'Não pode ser alterada', 'linum 2.54: nem com a liberação do CV o valor muda');
select set_config('lin.corrigir_cv', '', false);
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_venda_cancelar((select v from lin_vd where k = 'cv1')::bigint, 'teste do CV');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
insert into lin_vd values ('cv4', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 10)), 'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito', 'valor', 10, 'parcelas', 1, 'cv', '189435334'))))::text);
select pg_temp.ok((select v from lin_vd where k = 'cv4') is not null, 'linum 2.54: CV de venda cancelada pode ser usado de novo');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_venda_cancelar((select v from lin_vd where k = x)::bigint, 'teste do CV') from unnest(array['cv0', 'cv2', 'cv3', 'cv4']) x;
reset role;
reset request.jwt.claim.sub;

-- ================================================================ Atendimentos de TI (atd_)
reset role; reset request.headers;
select pg_temp.ok((select situacao = 'oculto' and manual_url like '/apps/atendimentos/ajuda/%' from apps where id = 'atendimentos'),
  'atendimentos: app cadastrado fora da vitrine');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
insert into atd_empreendimentos (sigla, nome, cod_equip) values ('SVS', 'Vogue', 'SVS'), ('Rio2Pom', 'Rio2', 'R2P');
select pg_temp.erro2($$insert into atd_empreendimentos (sigla, nome, cod_equip) values ('svs', 'Outro', 'XX1')$$, 'duplicate', 'atendimentos: sigla repetida (maiúscula/minúscula) recusada');
select pg_temp.erro2($$insert into atd_empreendimentos (sigla, nome, cod_equip) values ('ABC', 'Outro', 'R2P')$$, 'duplicate', 'atendimentos: código de equipamento repetido recusado');
insert into atd_chamados (sigla, abertura, resumo, descricao, tipo, solicitante) values ('SVS', '2026-10-01', ' Impressora ', 'Impressora não imprime', 'Suporte TI', 'Ana');
select pg_temp.ok((select numero = 1 and status = 'Aberto' and fechamento is null and resumo = 'Impressora' from atd_chamados),
  'atendimentos: chamado novo sem andamento fica Aberto');
insert into atd_andamentos (numero, data, fechado, texto) values (1, '2026-10-02', false, 'Aguardando toner');
select pg_temp.ok((select status = 'Aberto' from atd_chamados where numero = 1), 'atendimentos: andamento aberto mantém o chamado aberto');
insert into atd_andamentos (numero, data, fechado, texto) values (1, '2026-10-05', true, 'Toner trocado');
select pg_temp.ok((select status = 'Aberto' from atd_chamados where numero = 1), 'atendimentos: só fecha com todos os andamentos fechados');
update atd_andamentos set fechado = true where texto = 'Aguardando toner';
select pg_temp.ok((select status = 'Fechado' and fechamento = '2026-10-05' from atd_chamados where numero = 1),
  'atendimentos: todos fechados = Fechado, na data do último andamento');
delete from atd_andamentos where texto = 'Toner trocado';
select pg_temp.ok((select status = 'Fechado' and fechamento = '2026-10-02' from atd_chamados where numero = 1),
  'atendimentos: excluir andamento recalcula o fechamento');
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'atendimento_andamento_alterado' and detalhes->'antes' = '{"fechado":false}'
                     and detalhes->'depois' = '{"fechado":true}' and detalhes->>'situacao_chamado' = 'Fechado')
  and (select count(*) = 1 from auditoria where acao = 'atendimento_andamento_excluido' and detalhes->>'texto' = 'Toner trocado')
  and (select count(*) = 1 from auditoria where acao = 'atendimento_chamado_aberto' and (detalhes->>'chamado')::int = 1),
  'atendimentos: auditoria do chamado e dos andamentos (alteração só com o que mudou)');
select pg_temp.erro2($$update atd_chamados set status = 'Aberto' where numero = 1$$, 'permission denied', 'atendimentos: a tela não grava a situação');
update atd_chamados set solicitante = 'Ana Paula' where numero = 1;
select pg_temp.ok((select detalhes->'antes' = '{"solicitante":"Ana"}' from auditoria where acao = 'atendimento_chamado_alterado'),
  'atendimentos: alteração do chamado auditada com antes e depois');
-- equipamentos
insert into atd_equipamentos (sigla, prefixo, marca, modelo, usuario, setor) values ('SVS', 'NB', 'Lenovo', 'E480', 'Robson', 'Operações');
insert into atd_equipamentos (sigla, prefixo, marca) values ('SVS', 'NB', 'Dell');
insert into atd_equipamentos (sigla, prefixo, marca, vinculado_a, usuario) values ('SVS', 'MM', 'Kingston', 'NBSVS0001', 'ignorado');
select pg_temp.ok((select string_agg(codigo || ':' || tipo || ':' || usuario, ',' order by codigo) from atd_equipamentos)
                   = 'MMSVS0001:Memória:,NBSVS0001:Notebook:Robson,NBSVS0002:Notebook:',
  'atendimentos: código gerado (prefixo + código do empreendimento + 4 dígitos); item usa o usuário do equipamento');
select pg_temp.ok((select string_agg(evento, ' | ' order by id) from atd_equip_historico where codigo = 'NBSVS0001')
                   = 'Cadastrado · usuário Robson | Item MMSVS0001 (Memória) instalado',
  'atendimentos: histórico do cadastro e do item instalado');
select atd_equip_alterar('NBSVS0001', '{"usuario":"Carla","situacao":"Manutenção"}', '2026-10-20');
select pg_temp.ok((select string_agg(data || ' ' || evento, ' | ' order by id) from atd_equip_historico where codigo = 'NBSVS0001' and data = '2026-10-20')
                   = '2026-10-20 Usuário: Robson → Carla | 2026-10-20 Situação: Em uso → Manutenção',
  'atendimentos: alteração com a data informada gera um evento por mudança');
select atd_equip_alterar('MMSVS0001', '{"vinculado_a":"NBSVS0002"}');
select pg_temp.ok((select evento from atd_equip_historico where codigo = 'MMSVS0001' order by id desc limit 1) = 'Instalado em NBSVS0002 (antes em NBSVS0001)'
  and (select evento from atd_equip_historico where codigo = 'NBSVS0001' order by id desc limit 1) = 'Item MMSVS0001 (Memória) removido',
  'atendimentos: trocar o item de equipamento registra nos três históricos');
select pg_temp.erro2($$select atd_equip_alterar('NBSVS0002', '{"vinculado_a":"NBSVS0001"}')$$, 'itens instalados', 'atendimentos: equipamento com itens não é instalado em outro');
select pg_temp.erro2($$insert into atd_equipamentos (sigla, prefixo, vinculado_a) values ('Rio2Pom', 'MN', 'NBSVS0001')$$, 'outro empreendimento', 'atendimentos: item só em equipamento do mesmo empreendimento');
select pg_temp.erro2($$update atd_empreendimentos set cod_equip = 'VSQ' where sigla = 'SVS'$$, 'não pode mudar', 'atendimentos: código do empreendimento fixo depois dos equipamentos');
select pg_temp.erro2($$update atd_equip_historico set evento = 'x'$$, 'permission denied', 'atendimentos: histórico do equipamento não se altera pela tela');
select pg_temp.erro2($$delete from atd_equipamentos where codigo = 'NBSVS0002'$$, 'permission denied', 'atendimentos: equipamento não se apaga (vira Baixado)');
insert into atd_chamado_equip values (1, 'NBSVS0001');
insert into atd_chamados (sigla, abertura, descricao) values ('Rio2Pom', '2026-10-10', 'Sem internet');
select pg_temp.erro2($$insert into atd_chamado_equip values (2, 'NBSVS0001')$$, 'não é do empreendimento', 'atendimentos: equipamento só em chamado do mesmo empreendimento');
select pg_temp.erro2($$update atd_chamados set sigla = 'Rio2Pom' where numero = 1$$, 'Desvincule', 'atendimentos: trocar empreendimento exige desvincular os equipamentos');
-- cliente: só lê o empreendimento liberado
insert into atd_acessos values ('00000000-0000-0000-0000-00000000000b', 'SVS');
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'atendimento_acesso_liberado' and detalhes->>'empreendimento' = 'SVS'),
  'atendimentos: acesso liberado auditado');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 1 from atd_chamados) and (select count(*) = 1 from atd_empreendimentos) and (select count(*) = 1 from atd_andamentos)
  and (select count(*) = 3 from atd_equipamentos) and (select count(*) = 1 from atd_chamado_equip) and (select count(*) > 0 from atd_equip_historico),
  'atendimentos: cliente lê só o empreendimento liberado');
update atd_chamados set resumo = 'hack';
delete from atd_andamentos;
insert into atd_andamentos (numero, data, texto) select 1, '2026-10-29', 'x' where false;
select pg_temp.erro2($$insert into atd_andamentos (numero, data, texto) values (1, '2026-10-29', 'x')$$, 'row-level security', 'atendimentos: cliente não registra andamento');
select pg_temp.erro2($$select atd_equip_alterar('NBSVS0001', '{"usuario":"x"}')$$, 'equipe Nervia', 'atendimentos: cliente não altera equipamento');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.ok((select resumo = 'Impressora' from atd_chamados where numero = 1) and (select count(*) = 1 from atd_andamentos),
  'atendimentos: cliente não altera nem apaga');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from atd_chamados) and (select count(*) = 0 from atd_equipamentos), 'atendimentos: login sem acesso não vê nada');
reset role;
-- carga: mantém número, código e histórico, sem auditoria por linha; a sequência continua do maior número
begin;
set local atd.carga = 'sim';
insert into atd_chamados (numero, sigla, abertura, descricao) values (300, 'SVS', '2026-01-02', 'Antigo');
insert into atd_andamentos (numero, data, fechado, texto) values (300, '2026-01-03', true, 'Feito');
insert into atd_equipamentos (codigo, seq, sigla, prefixo) values ('DTSVS0007', 7, 'SVS', 'DT');
insert into atd_equip_historico (codigo, data, evento) values ('DTSVS0007', '2026-01-02', 'Cadastrado');
commit;
select setval('atd_chamados_numero_seq', (select max(numero) from atd_chamados));
select pg_temp.ok((select status = 'Fechado' from atd_chamados where numero = 300)
  and (select count(*) = 1 from atd_equip_historico where codigo = 'DTSVS0007')
  and (select count(*) = 0 from auditoria where detalhes->>'chamado' = '300' or detalhes->>'equipamento' = 'DTSVS0007'),
  'atendimentos: carga sem auditoria por linha, com status calculado e histórico trazido');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
insert into atd_chamados (sigla, abertura, descricao) values ('SVS', '2026-10-29', 'Novo');
insert into atd_equipamentos (sigla, prefixo) values ('SVS', 'DT');
select pg_temp.ok((select max(numero) = 301 from atd_chamados) and exists (select 1 from atd_equipamentos where codigo = 'DTSVS0008'),
  'atendimentos: depois da carga a numeração continua');
reset role;

-- ---------------------------------------------------------------- Mídia Indoor (mi_)
reset role;
create temp table mit (k text primary key, v text);
grant all on mit to anon, authenticated, service_role;
select pg_temp.ok((select count(*) = 1 from apps where id = 'midia' and situacao = 'disponivel' and manual_url = '/apps/midia/ajuda/manual.html'), 'midia: app cadastrado, na vitrine (12/11), com cartão e manual');
select pg_temp.ok((select pasta_id = '1AbC_def-GHIjkl' and chave = '0-xYz' from mi_pasta_do_link('https://drive.google.com/drive/u/0/folders/1AbC_def-GHIjkl?resourcekey=0-xYz&usp=sharing'))
  and (select pasta_id = '1AbC_def-GHIjkl' from mi_pasta_do_link('https://drive.google.com/open?id=1AbC_def-GHIjkl'))
  and (select pasta_id = '' from mi_pasta_do_link('https://exemplo.com/x')), 'midia: link da pasta do Drive reconhecido');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
insert into mi_contas (id, nome) values ('40000000-0000-0000-0000-000000000001', 'Loja A'), ('40000000-0000-0000-0000-000000000002', 'Loja B');
insert into mi_acessos values ('00000000-0000-0000-0000-00000000000b', '40000000-0000-0000-0000-000000000001');
select pg_temp.ok(exists (select 1 from auditoria where acao = 'midia_conta_criada') and exists (select 1 from auditoria where acao = 'midia_acesso_liberado'), 'midia: conta e acesso auditados');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 1 from mi_contas), 'midia: cliente vê só a conta liberada');
select pg_temp.erro2('select mi_conta_salvar(''40000000-0000-0000-0000-000000000001'', ''https://exemplo.com'', 10)', 'não reconhecido', 'midia: link que não é de pasta é recusado');
select pg_temp.erro2('select mi_conta_salvar(''40000000-0000-0000-0000-000000000002'', '''', 10)', 'Sem acesso', 'midia: cliente não mexe na conta de outro');
select pg_temp.erro2('insert into mi_contas (nome) values (''X'')', 'row-level', 'midia: cliente não cria conta');
select mi_conta_salvar('40000000-0000-0000-0000-000000000001', 'https://drive.google.com/drive/folders/PASTAprincipal01?usp=sharing', 12);
reset role;
select pg_temp.ok((select pasta_id = 'PASTAprincipal01' and tempo_imagem_s = 12 from mi_contas where id = '40000000-0000-0000-0000-000000000001')
  and exists (select 1 from auditoria where acao = 'midia_pasta_alterada'), 'midia: cliente cola o link da pasta (auditado)');
set role authenticated;
select pg_temp.erro2('select mi_sinc_gravar(''40000000-0000-0000-0000-000000000001'', ''[]'', null)', 'permission', 'midia: tela não grava a sincronização');
reset role;
set role service_role;
select pg_temp.ok(mi_sinc_reservar('40000000-0000-0000-0000-000000000001', 300) and not mi_sinc_reservar('40000000-0000-0000-0000-000000000001', 300)
  and not mi_sinc_reservar('40000000-0000-0000-0000-000000000002', 300), 'midia: uma sincronização por vez; conta sem pasta não sincroniza');
select mi_sinc_gravar('40000000-0000-0000-0000-000000000001', '[
  {"drive_id":"PASTAprincipal01","nome":"Pasta principal","raiz":true,"arquivos":[]},
  {"drive_id":"SUBhall","nome":"Hall","arquivos":[
    {"drive_id":"F1","nome":"01_promo.mp4","mime":"video/mp4","md5":"aa","tamanho":1000,"tipo":"video","situacao":"ok","largura":1920,"altura":1080,"duracao_s":30,"codec":"H.264"},
    {"drive_id":"F2","nome":"02_cardapio.jpg","mime":"image/jpeg","md5":"bb","tamanho":10,"tipo":"imagem","situacao":"ok"},
    {"drive_id":"F3","nome":"03_iphone.mp4","mime":"video/mp4","md5":"cc","tamanho":10,"tipo":"video","situacao":"recusado","motivo":"H.265"}]}]', null);
select pg_temp.ok((select count(*) = 2 from mi_playlists) and (select string_agg(nome, ',' order by posicao) from mi_midias) = '01_promo.mp4,02_cardapio.jpg,03_iphone.mp4',
  'midia: subpastas viram playlists e arquivos ficam na ordem');
select pg_temp.ok((mi_tv_codigo('aparelho-teste-01', '1.2.3.4') ->> 'codigo') = (mi_tv_codigo('aparelho-teste-01', '1.2.3.4') ->> 'codigo'), 'midia: TV recebe o mesmo código enquanto vale');
insert into mit select 'cod', mi_tv_codigo('aparelho-teste-01', '1.2.3.4') ->> 'codigo';
select pg_temp.ok((select v ~ '^[A-HJ-NP-Z2-9]{6}$' from mit where k = 'cod'), 'midia: código de 6 caracteres sem 0/O/1/I');
select pg_temp.ok((mi_tv_aguardar('aparelho-teste-01', (select v from mit where k = 'cod')) ->> 'situacao') = 'aguardando', 'midia: TV aguarda o vínculo');
reset role;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2('select * from mi_codigos_vinculo', 'permission', 'midia: tela não lê os códigos');
select pg_temp.erro2('select mi_vincular(''ZZZZZZ'', ''40000000-0000-0000-0000-000000000001'', ''Hall'', null)', 'não encontrado', 'midia: código errado é recusado');
insert into mit select 'tela', mi_vincular(lower((select v from mit where k = 'cod')), '40000000-0000-0000-0000-000000000001', 'Hall de entrada',
  (select id from mi_playlists where drive_id = 'SUBhall'));
reset role;
select pg_temp.ok(exists (select 1 from auditoria where acao = 'midia_tv_vinculada' and detalhes->>'playlist' = 'Hall'), 'midia: cliente vincula a TV pelo código (auditado)');
set role authenticated;
select pg_temp.erro2('select mi_vincular(''' || (select v from mit where k = 'cod') || ''', ''40000000-0000-0000-0000-000000000001'', ''Outra'', null)', 'já foi usado', 'midia: código só vale uma vez');
select pg_temp.erro2('select token_hash from mi_telas', 'permission', 'midia: tela não lê o hash do token');
select pg_temp.erro2('update mi_telas set nome = ''x''', 'permission', 'midia: TV só muda pelas funções');
reset role;
set role service_role;
insert into mit select 'tok', mi_tv_aguardar('aparelho-teste-01', (select v from mit where k = 'cod')) ->> 'token';
select pg_temp.ok((select length(v) = 64 from mit where k = 'tok'), 'midia: TV recebe o token depois do vínculo');
select pg_temp.ok((mi_tv_aguardar('aparelho-teste-01', (select v from mit where k = 'cod')) ->> 'situacao') = 'usado', 'midia: token entregue uma vez só');
select pg_temp.ok(mi_tv_tela((select v from mit where k = 'tok')) = (select v::uuid from mit where k = 'tela') and mi_tv_tela('errado') is null, 'midia: token identifica a TV');
select pg_temp.ok(mi_tv_sinal((select v from mit where k = 'tok'), '{"versao_app":"1.0","modelo":"Box X","espaco_livre_mb":"5000","erros":[{"nome":"a.mp4","erro":"não toca"}]}'), 'midia: sinal de vida aceito');
select pg_temp.ok((select ultimo_sinal is not null and modelo = 'Box X' and espaco_livre_mb = 5000 and jsonb_array_length(erros) = 1 from mi_telas), 'midia: sinal grava aparelho, espaço e erros');
select pg_temp.ok(mi_tv_sinal((select v from mit where k = 'tok'), '{"tela_largura":"3840","tela_altura":"2160"}') is not null, 'midia: sinal com a resolução da tela');
reset role;
update mi_telas set ultimo_sinal = now() - interval '1 minute';
set role service_role;
select mi_tv_sinal((select v from mit where k = 'tok'), '{"tela_largura":3840,"tela_altura":2160}');
select pg_temp.ok((select tela_largura = 3840 and tela_altura = 2160 from mi_telas), 'midia: resolução da tela gravada');
reset role;
update mi_telas set ultimo_sinal = now() - interval '1 minute';
set role service_role;
select mi_tv_sinal((select v from mit where k = 'tok'), '{"tela_largura":"99999","tela_altura":"x"}');
select pg_temp.ok((select tela_largura = 3840 and tela_altura = 2160 from mi_telas), 'midia: resolução estranha não apaga a anterior');
-- tempo de tela (18/11/2026): a TV manda lotes de exibições; o servidor guarda o resumo por TV × dia × mídia
insert into mit select 'agora', (extract(epoch from now()) * 1000)::bigint::text;
select pg_temp.ok(mi_tv_exibicoes((select v from mit where k = 'tok'), 'lote-0001-aaaa',
  jsonb_build_array(
    jsonb_build_object('id', 'F1', 'nome', '01_promo.mp4', 'tipo', 'video', 'inicio', (select v::bigint from mit where k = 'agora') - 60000, 'segundos', 30.04),
    jsonb_build_object('id', 'F1', 'nome', '01_promo.mp4', 'tipo', 'video', 'inicio', (select v::bigint from mit where k = 'agora') - 20000, 'segundos', 29.96),
    jsonb_build_object('id', 'F2', 'nome', '02_cardapio.jpg', 'inicio', (select v::bigint from mit where k = 'agora') - 30000, 'segundos', 10),
    jsonb_build_object('id', 'F2', 'nome', '02_cardapio.jpg', 'inicio', (select v::bigint from mit where k = 'agora'), 'segundos', 0.4),
    jsonb_build_object('id', 'F2', 'nome', 'velho.jpg', 'inicio', (select v::bigint from mit where k = 'agora') - 90 * 86400000::bigint, 'segundos', 10),
    jsonb_build_object('id', '../x', 'nome', 'x', 'inicio', (select v::bigint from mit where k = 'agora'), 'segundos', 10))) = 2,
  'midia: lote de exibições entra (curta, antiga e id estranho ignorados)');
select pg_temp.ok((select vezes = 2 and segundos = 60.0 and tipo = 'video' and nome = '01_promo.mp4' and tela_nome = 'Hall de entrada'
   and dia = (now() at time zone 'America/Sao_Paulo')::date from mi_exibicoes where drive_id = 'F1')
  and (select vezes = 1 and segundos = 10 and tipo = 'imagem' from mi_exibicoes where drive_id = 'F2'),
  'midia: resumo por dia (Brasília) com vezes, segundos e tipo (da mídia quando a TV não manda)');
select pg_temp.ok(mi_tv_exibicoes((select v from mit where k = 'tok'), 'lote-0001-aaaa',
  jsonb_build_array(jsonb_build_object('id', 'F1', 'nome', '01_promo.mp4', 'inicio', (select v::bigint from mit where k = 'agora'), 'segundos', 30))) = 0
  and (select vezes = 2 from mi_exibicoes where drive_id = 'F1'), 'midia: o mesmo lote mandado de novo não conta duas vezes');
select mi_tv_exibicoes((select v from mit where k = 'tok'), 'lote-0002-bbbb',
  jsonb_build_array(jsonb_build_object('id', 'F1', 'nome', '01_promo.mp4', 'inicio', (select v::bigint from mit where k = 'agora'), 'segundos', 30)));
select pg_temp.ok((select vezes = 3 and segundos = 90.0 from mi_exibicoes where drive_id = 'F1'), 'midia: lote novo soma no mesmo dia');
select pg_temp.ok(mi_tv_exibicoes('token-errado', 'lote-0003-cccc', '[]') is null, 'midia: token inválido não grava exibição');
select pg_temp.erro2('select mi_tv_exibicoes((select v from mit where k = ''tok''), ''x'', ''[]'')', 'Lote inválido', 'midia: lote com código estranho é recusado');
reset role;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 2 from mi_exibicoes), 'midia: cliente da conta lê o tempo de tela das TVs dele');
select pg_temp.erro2('select * from mi_exib_lotes', 'permission', 'midia: cliente não lê os lotes');
select pg_temp.erro2('update mi_exibicoes set vezes = 99', 'permission', 'midia: cliente não altera o tempo de tela');
select pg_temp.erro2('select mi_tv_exibicoes(''x'', ''lote-0004-dddd'', ''[]'')', 'permission', 'midia: tela não chama a função da TV');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from mi_exibicoes), 'midia: login sem acesso não vê o tempo de tela');
reset role;
set role service_role;
reset role;
-- código vencido
update mi_codigos_vinculo set expira_em = now() - interval '1 minute', tela_id = null, entregue = false where codigo = (select v from mit where k = 'cod');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2('select mi_vincular(''' || (select v from mit where k = 'cod') || ''', ''40000000-0000-0000-0000-000000000001'', ''Outra'', null)', 'venceu', 'midia: código vencido é recusado');
select mi_midia_tempo((select id from mi_midias where drive_id = 'F2'), 20);
select pg_temp.erro2('select mi_midia_tempo((select id from mi_midias where drive_id = ''F1''), 20)', 'Só imagens', 'midia: tempo só para imagem');
select pg_temp.ok((select tempo_s = 20 from mi_midias where drive_id = 'F2'), 'midia: tempo próprio da imagem');
select mi_tela_salvar((select v::uuid from mit where k = 'tela'), 'Hall L1', null);
select pg_temp.ok((select rotacao = 0 from mi_telas where id = (select v::uuid from mit where k = 'tela')), 'midia: TV nasce na posição normal (0)');
select mi_tela_girar((select v::uuid from mit where k = 'tela'), 90);
select pg_temp.ok((select rotacao = 90 from mi_telas where id = (select v::uuid from mit where k = 'tela')), 'midia: cliente gira a TV para em pé');
select pg_temp.erro2('select mi_tela_girar((select v::uuid from mit where k = ''tela''), 45)', 'Posição inválida', 'midia: só 0, 90, 180 ou 270 graus');
select pg_temp.erro2('update mi_telas set rotacao = 180', 'permission', 'midia: posição só muda pela função');
-- 2.11: rodapé por cima do vídeo
select pg_temp.ok((select not rodape_ligado and rodape_texto = '' and rodape_marca from mi_telas where id = (select v::uuid from mit where k = 'tela')), 'rodape: nasce desligado e com a marca');
select mi_tela_rodape((select v::uuid from mit where k = 'tela'), true, '  Hall   L1 ', true);
select pg_temp.ok((select rodape_ligado and rodape_texto = 'Hall L1' from mi_telas where id = (select v::uuid from mit where k = 'tela')), 'rodape: cliente liga e escreve o texto (espaços arrumados)');
select pg_temp.erro2('select mi_tela_rodape((select v::uuid from mit where k = ''tela''), true, ''x'', false)', 'equipe Nervia', 'rodape: cliente não tira a marca');
select pg_temp.erro2('select mi_tela_rodape((select v::uuid from mit where k = ''tela''), true, repeat(''x'', 61), true)', '60 caracteres', 'rodape: texto até 60 caracteres');
select pg_temp.erro2('update mi_telas set rodape_marca = false', 'permission', 'rodape: só muda pela função');
reset role;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select mi_tela_rodape((select v::uuid from mit where k = 'tela'), true, 'Hall L1', false);
reset role;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select not rodape_marca from mi_telas where id = (select v::uuid from mit where k = 'tela')), 'rodape: equipe Nervia tira a marca');
select mi_tela_rodape((select v::uuid from mit where k = 'tela'), false, 'Hall L1', false);
select pg_temp.ok((select not rodape_ligado and not rodape_marca from mi_telas where id = (select v::uuid from mit where k = 'tela')), 'rodape: cliente desliga sem trazer a marca de volta');
reset role;
select pg_temp.ok((select count(*) = 3 from auditoria where acao = 'midia_rodape_alterado') and exists (select 1 from auditoria where acao = 'midia_rodape_alterado' and detalhes->'depois'->>'marca' = 'false' and detalhes->'antes'->>'marca' = 'true'), 'rodape: mudanças auditadas com antes e depois');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
reset role;
select pg_temp.ok(exists (select 1 from auditoria where acao = 'midia_playlist_trocada') and exists (select 1 from auditoria where acao = 'midia_rotacao_alterada' and detalhes->>'depois' = '90'), 'midia: troca de playlist e de posição auditadas');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from mi_telas) and (select count(*) = 0 from mi_midias), 'midia: login sem acesso não vê nada');
select pg_temp.erro2('select mi_desvincular((select v::uuid from mit where k = ''tela''))', 'não encontrada', 'midia: outro login não desvincula');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select mi_desvincular((select v::uuid from mit where k = 'tela'));
reset role;
set role service_role;
select pg_temp.ok(mi_tv_tela((select v from mit where k = 'tok')) is null and not mi_tv_sinal((select v from mit where k = 'tok'), '{}'), 'midia: TV desvinculada perde o token');
reset role;
select pg_temp.ok(exists (select 1 from auditoria where acao = 'midia_tv_desvinculada'), 'midia: desvínculo auditado');
select pg_temp.ok((select count(*) = 2 from mi_exibicoes where tela_nome in ('Hall de entrada', 'Hall L1')), 'midia: tempo de tela continua depois do desvínculo da TV');
-- pasta trocada: playlists da pasta antiga somem
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select mi_conta_salvar('40000000-0000-0000-0000-000000000001', 'https://drive.google.com/drive/folders/OUTRApasta0001', 12);
select pg_temp.ok((select count(*) = 0 from mi_playlists), 'midia: trocar a pasta limpa as playlists antigas');
reset role;

-- ------------------------------------------------------------------ preços dos apps (percentual do salário mínimo)
select pg_temp.ok(preco_arredondar(40.525) = 39.90 and preco_arredondar(97.26) = 94.90 and preco_arredondar(24.315) = 24.90 and preco_arredondar(1) = 4.90, 'precos: arredonda para múltiplo de 5 menos 0,10');
select pg_temp.ok((select valor = 39.90 and percentual = 2.5 and sm_referencia = 1621 from preco_itens where id = 'notas')
  and (select valor = 94.90 from preco_itens where id = 'compras') and (select valor = 129.90 from preco_itens where id = 'telefonia')
  and (select valor is null and cobranca = 'negociar' from preco_itens where id = 'linum'), 'precos: valores iniciais aprovados');
select pg_temp.ok((select count(*) = 11 from preco_historico where antes is null), 'precos: criação registrada no histórico');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 0 from preco_itens) and (select count(*) = 0 from salario_minimo), 'precos: cliente não vê preços');
select pg_temp.erro2('select precos_lista()', 'Só a equipe', 'precos: cliente não lista');
select pg_temp.erro2('select preco_salvar(''{"id":"notas","percentual":1}'')', 'Só a equipe', 'precos: cliente não altera');
select pg_temp.erro2('select salario_minimo_salvar(''2027-01-01'', 1741, ''x'')', 'Só a equipe', 'precos: cliente não cadastra salário mínimo');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.erro2('update preco_itens set valor = 1', 'permission', 'precos: tabela só muda pelas funções');
select pg_temp.ok((select count(*) = 0 from precos_lista() where reajuste), 'precos: sem reajuste pendente com o mínimo atual');
-- mudar o percentual recalcula; mudar o valor à mão vale como aprovado
select preco_salvar('{"id":"midia","percentual":4}');
select pg_temp.ok((select valor = 64.90 and percentual = 4 from preco_itens where id = 'midia'), 'precos: novo percentual recalcula o valor');
select preco_salvar('{"id":"midia","valor":59.90,"motivo":"preço de lançamento"}');
select pg_temp.ok((select valor = 59.90 from preco_itens where id = 'midia') and (select r.reajuste from precos_lista() r where r.id = 'midia'), 'precos: valor à mão fica, e aparece como diferente do percentual');
select pg_temp.ok((select motivo = 'preço de lançamento' and (antes->>'valor')::numeric = 64.90 and (depois->>'valor')::numeric = 59.90 and depois ? 'valor' and not depois ? 'nome' from preco_historico where item_id = 'midia' order by id desc limit 1), 'precos: histórico guarda só o que mudou, com motivo');
select preco_salvar('{"id":"compras-oportunidades","modo":"fixo","valor":35}');
select preco_salvar('{"id":"notas","obs":"mais vendido"}');
select pg_temp.ok((select valor = 39.90 and obs = 'mais vendido' from preco_itens where id = 'notas'), 'precos: mudar só a observação mantém o valor');
select pg_temp.ok((select modo = 'fixo' and valor = 35 from preco_itens where id = 'compras-oportunidades'), 'precos: item com valor fixo');
select pg_temp.erro2('select preco_salvar(''{"id":"notas","valor":0}'')', 'maior que zero', 'precos: valor zero recusado');
select preco_salvar('{"id":"produtos","nome":"Controle de Produtos","unidade":"loja / mês","percentual":3}');
select pg_temp.ok((select valor = 49.90 from preco_itens where id = 'produtos'), 'precos: item novo');
-- salário mínimo novo só sugere; aprovação aplica
select salario_minimo_salvar(current_date - 1, 1741, 'Decreto de teste');
select pg_temp.ok((select valor = 39.90 from preco_itens where id = 'notas'), 'precos: mínimo novo não muda preço sozinho');
select preco_salvar('{"id":"licencas","obs":"por unidade"}');
select pg_temp.ok((select valor = 29.90 from preco_itens where id = 'licencas'), 'precos: editar o item não aplica o reajuste escondido');
select pg_temp.ok((select sugerido = 44.90 and reajuste from precos_lista() where id = 'notas') and (select not reajuste from precos_lista() where id = 'compras-oportunidades'), 'precos: sugere o reajuste (fixo não)');
select pg_temp.ok(precos_aprovar_reajuste(array['notas','compras'], null) = 2, 'precos: aprova os marcados');
select pg_temp.ok((select valor = 44.90 and sm_referencia = 1741 from preco_itens where id = 'notas') and (select valor = 104.90 from preco_itens where id = 'compras') and (select valor = 24.90 from preco_itens where id = 'painel-nf'), 'precos: só os aprovados mudam');
select pg_temp.erro2('delete from preco_historico', 'permission', 'precos: histórico não se apaga pela tela');
reset role;
select pg_temp.erro2('delete from preco_historico', 'somente inclusão', 'precos: histórico somente inclusão');
select pg_temp.ok(exists (select 1 from auditoria where acao = 'salario_minimo_cadastrado' and email = 'marco@nervia.com.br') and (select count(*) >= 2 from auditoria where acao = 'preco_alterado' and detalhes->>'motivo' like 'reajuste%'), 'precos: auditoria do mínimo e dos reajustes');


-- ---------------------------------------------------------------- linum 2.36: Gerencial (extratos bancários, regras, considerações)
reset role; reset request.headers;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok(lin_eh_dono(), 'linum gerencial: login b é Dono');
select lin_ger_regra_salvar('{"padrao":"RECEBIMENTO REDE","classe":"Receitas","classificacao":"Receitas","tipo":"credito"}');
select pg_temp.erro2($$select lin_ger_regra_salvar('{"padrao":"ab","classe":"Insumos"}')$$, 'ao menos 3', 'linum gerencial: regra com trecho curto recusada');
select pg_temp.erro2($$select lin_ger_regra_salvar('{"padrao":"PIX TESTE"}')$$, 'Escolha a classe', 'linum gerencial: regra sem classe recusada');
create temp table lin_gi as select lin_ger_importar(jsonb_build_object('conta', 'itau', 'arquivo', 'Extrato_Itau_202610.ofx', 'saldo_final', '11220.02', 'saldo_data', '2026-11-05',
  'lancamentos', jsonb_build_array(
    jsonb_build_object('chave', 'itau|2026-10-07|1500.00|recebimento rede|1', 'fitid', 'F1', 'data', '2026-10-07', 'descricao', 'RECEBIMENTO REDE', 'credito', 1500, 'debito', 0,
      'classe', 'Receitas', 'classificacao', 'Receitas', 'regra_id', (select max(id) from lin_ger_regras)),
    jsonb_build_object('chave', 'itau|2026-10-08|-286.71|boletos andrea|1', 'fitid', 'F2', 'data', '2026-10-08', 'descricao', 'BOLETO PAGO BOTOES ANDREA', 'credito', 0, 'debito', 286.71),
    jsonb_build_object('chave', 'itau|2026-10-09|-10000.00|pix gorette|1', 'data', '2026-10-09', 'descricao', 'PIX ENVIADO MARIA GORETTE', 'debito', 10000, 'classe', 'Retiradas', 'classificacao', 'Retirada Sócia')))) r;
select pg_temp.ok((select (r->>'novos')::int = 3 and (r->>'a_classificar')::int = 1 from lin_gi), 'linum gerencial: importa 3 lançamentos, 1 a classificar');
select pg_temp.ok((select classe = 'A classificar' and revisar from lin_ger_lancamentos where fitid = 'F2')
  and (select not revisar and regra_id is not null from lin_ger_lancamentos where fitid = 'F1'), 'linum gerencial: sem classe fica "A classificar"');
select pg_temp.ok((select de = '2026-10-07' and ate = '2026-10-09' and novos = 3 and saldo_final = 11220.02 from lin_ger_importacoes), 'linum gerencial: importação com período e saldo');
-- mesmo arquivo de novo: nada entra (chave e FITID)
select pg_temp.ok((lin_ger_importar(jsonb_build_object('conta', 'itau', 'arquivo', 'de novo', 'lancamentos', jsonb_build_array(
    jsonb_build_object('chave', 'itau|2026-10-07|1500.00|recebimento rede|1', 'data', '2026-10-07', 'credito', 1500),
    jsonb_build_object('chave', 'outra-chave', 'fitid', 'F2', 'data', '2026-10-08', 'debito', 286.71)))) ->> 'repetidos')::int = 2
  and (select count(*) = 3 from lin_ger_lancamentos), 'linum gerencial: o mesmo lançamento não entra duas vezes (chave ou FITID)');
select pg_temp.erro2($$select lin_ger_importar('{"conta":"bradesco","lancamentos":[{"chave":"x","data":"2026-10-01","credito":1}]}')$$, 'Itaú ou Nubank', 'linum gerencial: conta inválida');
select pg_temp.erro2($$select lin_ger_importar('{"conta":"nubank","lancamentos":[{"chave":"y","data":"2026-10-01","credito":-1}]}')$$, 'negativos', 'linum gerencial: valor negativo recusado');
select pg_temp.ok((select count(*) = 1 from lin_ger_importacoes where arquivo = 'de novo'), 'linum gerencial: importação recusada não deixa registro');
-- classificar
select pg_temp.ok(lin_ger_classificar(jsonb_build_object('ids', jsonb_build_array((select id from lin_ger_lancamentos where fitid = 'F2')), 'classe', 'Insumos', 'classificacao', 'Aviamentos')) = 1, 'linum gerencial: classificar devolve a quantidade');
select pg_temp.ok((select classe = 'Insumos' and classificacao = 'Aviamentos' and not revisar and alterado_nome <> '' from lin_ger_lancamentos where fitid = 'F2'), 'linum gerencial: classificar');
select pg_temp.erro2($$select lin_ger_classificar('{"ids":[1],"classe":"A classificar"}')$$, 'classe de verdade', 'linum gerencial: não volta para "A classificar"');
select pg_temp.erro2($$select lin_ger_classificar('{"ids":[999999],"classe":"Insumos"}')$$, 'não encontrado', 'linum gerencial: lançamento inexistente');
select pg_temp.erro2($$select lin_ger_lancamento_excluir((select id from lin_ger_lancamentos where fitid = 'F1'), 'x')$$, 'motivo', 'linum gerencial: excluir exige motivo');
select lin_ger_lancamento_excluir((select id from lin_ger_lancamentos where fitid = 'F1'), 'transferência que falhou');
select pg_temp.ok((select count(*) = 2 from lin_ger_lancamentos), 'linum gerencial: excluir com motivo');
-- fora do banco (à mão)
select pg_temp.erro2($$select lin_ger_lancamento_incluir('{"data":"2026-08-17","descricao":"Aporte","valor":10610,"classe":"Aportes"}')$$, 'por que', 'linum gerencial: fora do banco exige o motivo');
select pg_temp.erro2($$select lin_ger_lancamento_incluir('{"data":"2099-01-01","descricao":"Aporte","valor":1,"classe":"Aportes","observacao":"pagou a fatura"}')$$, 'futura', 'linum gerencial: fora do banco sem data futura');
select lin_ger_lancamento_incluir('{"data":"2026-08-17","descricao":"Aporte não-bancário","valor":10610,"classe":"Aportes","classificacao":"Aporte Gorette","observacao":"pagou a fatura com recursos próprios"}');
select pg_temp.ok((select conta = 'socia' and credito = 10610 and debito = 0 and not revisar and chave like 'manual|%' from lin_ger_lancamentos where classe = 'Aportes'), 'linum gerencial: lançamento fora do banco');
select lin_ger_lancamento_excluir((select id from lin_ger_lancamentos where conta = 'socia'), 'teste do lançamento à mão');
-- tela não escreve direto
select pg_temp.erro2($$update lin_ger_lancamentos set classe = 'X'$$, 'permission', 'linum gerencial: tela não altera direto');
select pg_temp.erro2($$insert into lin_ger_consideracoes (mes) values ('2026-10')$$, 'permission', 'linum gerencial: considerações não se gravam pela tela');
-- vendedora e estoque não veem nem gravam
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok(not lin_eh_dono() and (select count(*) = 0 from lin_ger_lancamentos) and (select count(*) = 0 from lin_ger_regras), 'linum gerencial: vendedora não vê nada');
select pg_temp.erro2($$select lin_ger_classificar('{"ids":[1],"classe":"Insumos"}')$$, 'Somente o Dono', 'linum gerencial: vendedora não classifica');
select pg_temp.erro2($$select lin_ger_importar('{"conta":"itau","lancamentos":[{"chave":"z","data":"2026-10-01","credito":1}]}')$$, 'Somente o Dono', 'linum gerencial: vendedora não importa');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2($$select _lin_ger_consideracao_gravar('2026-10','x','B','','[]','',null)$$, 'permission', 'linum gerencial: considerações: função fechada até para o Dono');
set role anon;
select pg_temp.erro2($$select count(*) from lin_ger_lancamentos$$, 'permission', 'linum gerencial: anônimo não lê');
reset role;
-- considerações pelo SQL da equipe Nervia (sem login)
select _lin_ger_consideracao_gravar('2026-10', 'Outubro / 2026', 'B', 'Bom', '[{"rot":"Receita total","val":"R$ 77.988","cor":"pos"}]', '<p>Texto</p>', 'Claude (Nervia)');
select _lin_ger_consideracao_gravar('2026-10', 'Outubro / 2026', 'A', 'Excelente', '[]', '<p>Revisto</p>', 'Claude (Nervia)');
select pg_temp.ok((select nota = 'A' and corpo = '<p>Revisto</p>' from lin_ger_consideracoes where mes = '2026-10'), 'linum gerencial: considerações regravadas');
select pg_temp.ok((select count(*) = 2 from auditoria where acao = 'linum_gerencial_consideracao')
  and exists (select 1 from auditoria where acao = 'linum_gerencial_importado' and (detalhes->>'novos')::int = 3)
  and exists (select 1 from auditoria where acao = 'linum_gerencial_classificado' and detalhes->'lancamentos'->0->'antes'->>'classe' = 'A classificar')
  and exists (select 1 from auditoria where acao = 'linum_gerencial_lancamento_excluido' and detalhes->>'motivo' = 'transferência que falhou')
  and exists (select 1 from auditoria where acao = 'linum_gerencial_regra_criada')
  and exists (select 1 from auditoria where acao = 'linum_gerencial_lancamento_incluido' and (detalhes->>'valor')::numeric = 10610), 'linum gerencial: auditoria de tudo');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 1 from lin_ger_consideracoes), 'linum gerencial: Dono lê as considerações');
select lin_ger_regra_salvar(jsonb_build_object('id', (select max(id) from lin_ger_regras), 'ativo', false));
select pg_temp.ok((select not ativo and padrao = 'RECEBIMENTO REDE' from lin_ger_regras), 'linum gerencial: desativar regra mantém o resto');
select lin_ger_regra_excluir((select max(id) from lin_ger_regras));
select pg_temp.ok((select count(*) = 0 from lin_ger_regras), 'linum gerencial: excluir regra');
reset role;


-- ---------------------------------------------------------------- linum 2.37: Gerencial — vendas da Rede, outras vendas, terminais
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_ger_terminal_salvar('SD000001', 'Ipanema');
select lin_ger_terminal_salvar('SD000002', 'Gávea', 'segunda maquininha');
select pg_temp.erro2($$select lin_ger_terminal_salvar('SD000003', '')$$, 'loja do terminal', 'linum gerencial vendas: terminal sem loja');
create temp table lin_gr as select lin_ger_rede_importar(jsonb_build_object('arquivo', 'Rede_Rel_Vendas_10_2026.csv', 'vendas', jsonb_build_array(
  jsonb_build_object('chave', '2026-10-03|15:10:00|SD000001|500.00|1', 'nsu', '111', 'data', '2026-10-03', 'hora', '15:10', 'terminal', 'SD000001', 'modalidade', 'crédito',
    'tipo', 'parcelado sem juros', 'parcelas', 3, 'bandeira', 'Visa', 'bruto', 500, 'mdr_pct', 2.6, 'mdr_val', 13, 'ant_pct', 2, 'ant_val', 10, 'tx_pct', 4.6, 'tx_val', 23, 'liquido', 477),
  jsonb_build_object('chave', '2026-10-04|11:00:00|SD000002|200.00|1', 'nsu', '112', 'data', '2026-10-04', 'hora', '11:00', 'terminal', 'SD000002', 'modalidade', 'débito', 'bruto', 200, 'liquido', 198),
  jsonb_build_object('chave', '2026-10-05|12:00:00|XX999|80.00|1', 'data', '2026-10-05', 'hora', '12:00', 'terminal', 'XX999', 'modalidade', 'crédito', 'bruto', 80)))) r;
select pg_temp.ok((select (r->>'novas')::int = 3 and (r->>'sem_loja')::int = 1 from lin_gr), 'linum gerencial vendas: importa 3 vendas, 1 sem loja');
select pg_temp.ok((select loja = 'Gávea' from lin_ger_rede where nsu = '112') and (select loja = 'Não identificada' and liquido = 80 from lin_ger_rede where terminal = 'XX999'),
  'linum gerencial vendas: loja pelo terminal; líquido vazio = bruto');
select pg_temp.ok((lin_ger_rede_importar(jsonb_build_object('arquivo', 'de novo', 'vendas', jsonb_build_array(
    jsonb_build_object('chave', 'outra', 'nsu', '111', 'data', '2026-10-03', 'bruto', 500),
    jsonb_build_object('chave', '2026-10-04|11:00:00|SD000002|200.00|1', 'data', '2026-10-04', 'bruto', 200)))) ->> 'repetidas')::int = 2
  and (select count(*) = 3 from lin_ger_rede), 'linum gerencial vendas: a mesma venda não entra duas vezes (NSU ou chave)');
select pg_temp.erro2($$select lin_ger_rede_importar('{"vendas":[{"chave":"z","data":"2026-10-01","bruto":0}]}')$$, 'sem valor', 'linum gerencial vendas: venda sem valor recusada');
select pg_temp.erro2($$select lin_ger_rede_excluir((select id from lin_ger_rede where nsu = '111'), 'x')$$, 'motivo', 'linum gerencial vendas: excluir exige motivo');
select lin_ger_rede_excluir((select id from lin_ger_rede where nsu = '111'), 'cartão da própria sócia');
select pg_temp.ok((select count(*) = 2 from lin_ger_rede), 'linum gerencial vendas: excluir venda com motivo');
select lin_ger_outra_venda_salvar('{"data":"2026-10-31","loja":"Ipanema","valor":"1500.50","descricao":"Venda no caderno"}');
select lin_ger_outra_venda_salvar('{"data":"2026-04-30","loja":"Gávea","valor":-1,"descricao":"desconta a venda-teste"}');
select pg_temp.ok((select count(*) = 2 and sum(valor) = 1499.50 from lin_ger_outras_vendas), 'linum gerencial vendas: outras vendas (valor negativo aceito)');
select pg_temp.erro2($$select lin_ger_outra_venda_salvar('{"data":"2026-10-31","valor":10}')$$, 'loja', 'linum gerencial vendas: outra venda sem loja');
select lin_ger_outra_venda_excluir((select id from lin_ger_outras_vendas where valor = -1), 'lançada errado');
select pg_temp.erro2($$insert into lin_ger_rede (data, bruto, chave) values ('2026-10-01', 1, 'x')$$, 'permission', 'linum gerencial vendas: tela não grava direto');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from lin_ger_rede) and (select count(*) = 0 from lin_ger_outras_vendas) and (select count(*) = 0 from lin_ger_terminais), 'linum gerencial vendas: vendedora não vê');
select pg_temp.erro2($$select lin_ger_outra_venda_salvar('{"data":"2026-10-31","loja":"Ipanema","valor":10}')$$, 'Somente o Dono', 'linum gerencial vendas: vendedora não grava');
reset role;
select pg_temp.ok((select count(*) = 2 from auditoria where acao = 'linum_gerencial_rede_importada')
  and exists (select 1 from auditoria where acao = 'linum_gerencial_rede_excluida' and detalhes->>'motivo' = 'cartão da própria sócia')
  and exists (select 1 from auditoria where acao = 'linum_gerencial_outra_venda_excluida')
  and exists (select 1 from auditoria where acao = 'linum_gerencial_terminal' and detalhes->>'loja' = 'Gávea'), 'linum gerencial vendas: auditoria');

-- ================================================================ Contratos (ctr_)
reset role; reset request.headers;
select pg_temp.ok((select situacao = 'disponivel' and manual_url = '/apps/contratos/ajuda/manual.html' and coalesce(demo_url, '') = '' from apps where id = 'contratos'), 'contratos 2.0: app na vitrine (disponível, sem demonstração), com cartão e manual');
select set_config('ctr.nervia', (select id::text from ctr_empresas where nome = 'Nervia'), false);
select pg_temp.ok((select count(*) = 1 from ctr_empresas) and (select foro_padrao = 'Foro Central da Comarca do Rio de Janeiro' and dia_nf = 5 and tolerancia = 0.05 from ctr_empresas where nome = 'Nervia'),
  'contratos 2.0: a Nervia é a primeira empresa, com os dados da configuração antiga');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2($$select ctr_cliente_salvar(jsonb_build_object('apelido', 'X', 'razao_social', 'X', 'empresa_id', current_setting('ctr.nervia')::bigint))$$, 'Somente o gestor', 'contratos: quem não é da empresa não grava');
select pg_temp.erro2($$insert into ctr_clientes (apelido, razao_social) values ('X', 'X')$$, 'permission', 'contratos: a tela não grava direto na tabela');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select ctr_imposto_salvar(current_setting('ctr.nervia')::bigint, '2024-01-01', 16.5);
select ctr_empresa_salvar(jsonb_build_object('id', current_setting('ctr.nervia')::bigint, 'contratada_nome', 'NERVIA TESTE', 'dia_nf', 5));
create temp table ctr_t (k text primary key, v bigint);
grant all on ctr_t to authenticated;
insert into ctr_t values ('lagos', ctr_cliente_salvar('{"apelido":"Park Lagos","razao_social":"FUNDO PARK LAGOS","cnpj":"34.147.021/0001-56","extrato_textos":["PARK LAGOS"]}'::jsonb || jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint)));
insert into ctr_t values ('rio2', ctr_cliente_salvar('{"apelido":"Rio2","razao_social":"EDIFICIO RIO 2","cnpj":"08935634000148"}'::jsonb || jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint)));
insert into ctr_t values ('pom', ctr_cliente_salvar('{"apelido":"POM","razao_social":"PENINSULA OPEN MALL"}'::jsonb || jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint)));
select pg_temp.ok((select cnpj = '34147021000156' from ctr_clientes where apelido = 'Park Lagos'), 'contratos: CNPJ guardado só com dígitos');
select ctr_cliente_salvar(jsonb_build_object('id', (select v from ctr_t where k = 'lagos'), 'foro', 'Foro da Comarca de Cabo Frio', 'foro_local', 'cidade de Cabo Frio, Estado do Rio de Janeiro'));
select pg_temp.ok((select foro = 'Foro da Comarca de Cabo Frio' and foro_local like 'cidade de Cabo Frio%' from ctr_clientes where apelido = 'Park Lagos')
  and (select foro = '' from ctr_clientes where apelido = 'Rio2') and (select foro_padrao = 'Foro Central da Comarca do Rio de Janeiro' from ctr_empresas where nome = 'Nervia'),
  'contratos 1.1: foro por cliente; vazio = o padrão da configuração (Rio)');
select pg_temp.erro2($$select ctr_cliente_salvar('{"apelido":"park lagos","razao_social":"Outro"}'::jsonb || jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint))$$, 'Já existe um cliente', 'contratos: nome curto repetido recusado');
select pg_temp.erro2($$select ctr_cliente_salvar('{"apelido":"Outro","razao_social":"Outro","cnpj":"34147021000156"}'::jsonb || jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint))$$, 'CNPJ', 'contratos: CNPJ repetido recusado');
select pg_temp.erro2($$select ctr_cliente_salvar('{"apelido":"Outro","razao_social":"Outro","cnpj":"123"}'::jsonb || jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint))$$, 'inválido', 'contratos: CNPJ com dígitos errados recusado');
insert into ctr_t values ('k1', ctr_contrato_salvar(jsonb_build_object('cliente_id', (select v from ctr_t where k = 'lagos'), 'inicio', '2026-01-01', 'fim', '2026-12-31',
  'valor_mensal', 3600, 'objeto', 'de consultoria de TI', 'assinantes', 'a@lagos.com', 'assinante_cliente', 'Ana Lagos, CPF 111.111.111-11', 'local_assinatura', 'Cabo Frio')));
select pg_temp.ok((select assinante_cliente = 'Ana Lagos, CPF 111.111.111-11' and assinantes = 'a@lagos.com' from ctr_contratos where id = (select v from ctr_t where k = 'k1')),
  'contratos 2.1: quem assina pelo cliente (nome) gravado junto com os e-mails');
select ctr_empresa_salvar(jsonb_build_object('id', current_setting('ctr.nervia')::bigint, 'contratada_assinante', 'Marco Teste, CPF 222.222.222-22'));
select pg_temp.ok((select contratada_assinante = 'Marco Teste, CPF 222.222.222-22' and contratada_nome = 'NERVIA TESTE' from ctr_empresas where id = current_setting('ctr.nervia')::bigint)
  and exists (select 1 from auditoria where acao = 'contratos_empresa_alterada' and detalhes -> 'depois' ->> 'contratada_assinante' = 'Marco Teste, CPF 222.222.222-22'),
  'contratos 2.1: quem assina pela empresa gravado (o resto mantido) e auditado');
select pg_temp.ok((select situacao = 'rascunho' and dia_vencimento = 30 and parcela_extra from ctr_contratos where id = (select v from ctr_t where k = 'k1')), 'contratos: contrato novo em rascunho, vence dia 30, com parcela extra');
select pg_temp.erro2($$select ctr_cobrancas_gerar((select v from ctr_t where k = 'k1'))$$, 'Gere o contrato', 'contratos: rascunho não gera cobranças');
select pg_temp.erro2($$select ctr_contrato_etapa((select v from ctr_t where k = 'k1'), 'encerrado')$$, 'Só contrato assinado', 'contratos: não encerra sem assinatura');
select ctr_contrato_etapa((select v from ctr_t where k = 'k1'), 'gerado', '2025-12-20');
select ctr_contrato_etapa((select v from ctr_t where k = 'k1'), 'enviado', '2025-12-21');
select pg_temp.erro2($$select ctr_contrato_etapa((select v from ctr_t where k = 'k1'), 'assinado', current_date + 5)$$, 'futuro', 'contratos: data no futuro recusada');
select ctr_contrato_etapa((select v from ctr_t where k = 'k1'), 'assinado', '2025-12-22');
select pg_temp.ok((select situacao = 'assinado' and gerado_em = '2025-12-20' and enviado_em = '2025-12-21' and assinado_em = '2025-12-22' from ctr_contratos where id = (select v from ctr_t where k = 'k1')),
  'contratos: etapas gerado → enviado → assinado com as datas');
select pg_temp.erro2($$select ctr_contrato_salvar(jsonb_build_object('id', (select v from ctr_t where k = 'k1'), 'valor_mensal', 3800))$$, 'informe o motivo', 'contratos: mudar valor depois de assinado exige motivo');
select ctr_contrato_salvar(jsonb_build_object('id', (select v from ctr_t where k = 'k1'), 'obs', 'contato: Douglas'));
select pg_temp.ok((select assinante_cliente = 'Ana Lagos, CPF 111.111.111-11' from ctr_contratos where id = (select v from ctr_t where k = 'k1')), 'contratos 2.1: salvar sem a chave mantém quem assina');
select pg_temp.ok((select ctr_cobrancas_gerar((select v from ctr_t where k = 'k1'))) = 13, 'contratos: gera 12 meses + parcela extra');
select pg_temp.ok((select ctr_cobrancas_gerar((select v from ctr_t where k = 'k1'))) = 0, 'contratos: gerar de novo não repete');
select pg_temp.ok((select vencimento = '2026-02-28' from ctr_cobrancas where competencia = '2026/02') and (select vencimento = '2026-12-30' and valor = 3600 from ctr_cobrancas where competencia = '2026/13'),
  'contratos: vencimento no último dia de fevereiro; parcela extra cheia em dezembro');
-- contrato que começa em novembro: parcela extra proporcional (2/12)
insert into ctr_t values ('k2', ctr_contrato_salvar(jsonb_build_object('cliente_id', (select v from ctr_t where k = 'rio2'), 'inicio', '2026-11-01', 'fim', '2026-12-31', 'valor_mensal', 2200)));
select ctr_contrato_etapa((select v from ctr_t where k = 'k2'), 'gerado');
select ctr_cobrancas_gerar((select v from ctr_t where k = 'k2'));
select pg_temp.ok((select count(*) = 3 from ctr_cobrancas where contrato_id = (select v from ctr_t where k = 'k2'))
  and (select valor = 366.67 and descricao like '%2/12%' from ctr_cobrancas where contrato_id = (select v from ctr_t where k = 'k2') and competencia = '2026/13'),
  'contratos: parcela extra proporcional aos meses do ano');
-- 2.2: outro contrato do mesmo cliente que cobre meses já cobrados não repete esses meses
insert into ctr_t values ('k22', ctr_contrato_salvar(jsonb_build_object('cliente_id', (select v from ctr_t where k = 'lagos'), 'inicio', '2026-12-01', 'fim', '2027-01-31', 'valor_mensal', 3600)));
select ctr_contrato_etapa((select v from ctr_t where k = 'k22'), 'gerado');
insert into ctr_t values ('k22n', ctr_cobrancas_gerar((select v from ctr_t where k = 'k22')));
select pg_temp.ok((select v = 1 from ctr_t where k = 'k22n')
  and (select array_agg(competencia order by competencia) = '{2027/01}' from ctr_cobrancas where contrato_id = (select v from ctr_t where k = 'k22'))
  and (select count(*) = 1 from ctr_cobrancas where cliente_id = (select v from ctr_t where k = 'lagos') and competencia = '2026/12'),
  'contratos 2.2: mês já cobrado em outro contrato do cliente (inclusive a parcela extra) não é criado de novo');
select pg_temp.ok(exists (select 1 from auditoria where acao = 'contratos_cobrancas_geradas' and detalhes -> 'puladas_outro_contrato' = '["2026/12", "2026/13"]'::jsonb)
  and exists (select 1 from ctr_eventos where contrato_id = (select v from ctr_t where k = 'k22') and detalhe like '%não repetidos): 2026/12, 2026/13%'),
  'contratos 2.2: meses pulados ficam na auditoria e no histórico do contrato');
-- NF
select pg_temp.erro2($$select ctr_nf_marcar(jsonb_build_object('ids', (select jsonb_agg(id) from ctr_cobrancas where competencia in ('2026/01','2026/02')), 'numero', '10'))$$,
  'uma cobrança por vez', 'contratos: número da NF só com uma cobrança');
select ctr_nf_marcar(jsonb_build_object('ids', (select jsonb_agg(id) from ctr_cobrancas where competencia in ('2026/01','2026/02') and contrato_id = (select v from ctr_t where k = 'k1')), 'data', '2026-01-05'));
select ctr_nf_marcar(jsonb_build_object('ids', jsonb_build_array((select id from ctr_cobrancas where competencia = '2026/03' and contrato_id = (select v from ctr_t where k = 'k1'))), 'numero', '123'));
select pg_temp.ok((select count(*) = 2 from ctr_cobrancas where nf_emitida and nf_data = '2026-01-05') and (select nf_numero = '123' and nf_emitida from ctr_cobrancas where competencia = '2026/03' and contrato_id = (select v from ctr_t where k = 'k1')),
  'contratos: NF marcada em lote (data) e com número');
select pg_temp.ok((select nf_situacao = 'atrasada' and situacao = 'atrasada' and dias_atraso > 0 from ctr_cobrancas_v where competencia = '2026/04' and cliente = 'Park Lagos'),
  'contratos: sem NF depois do dia 5 e sem pagamento depois do vencimento = atrasadas');
select pg_temp.ok((select nf_prazo = '2026-12-05' from ctr_cobrancas_v where competencia = '2026/13' and cliente = 'Park Lagos'), 'contratos: prazo da NF da parcela extra = 5 de dezembro');
-- baixa manual
select pg_temp.erro2($$select ctr_baixa(jsonb_build_object('id', (select id from ctr_cobrancas where competencia = '2026/01' and contrato_id = (select v from ctr_t where k = 'k1')), 'pago_em', '2026-01-26', 'valor_pago', 3500))$$,
  'explique a diferença', 'contratos: baixa com diferença exige observação');
select ctr_baixa(jsonb_build_object('id', (select id from ctr_cobrancas where competencia = '2026/01' and contrato_id = (select v from ctr_t where k = 'k1')), 'pago_em', '2026-01-26', 'valor_pago', 3600));
select pg_temp.ok((select situacao = 'paga' and imposto_pct = 16.5 and imposto = 594 and liquido = 3006 from ctr_cobrancas_v where competencia = '2026/01' and cliente = 'Park Lagos'),
  'contratos: paga no prazo; imposto 16,5% (R$ 594) e líquido (R$ 3.06)');
select ctr_imposto_salvar(current_setting('ctr.nervia')::bigint, '2026-02-01', 16);
select ctr_baixa(jsonb_build_object('id', (select id from ctr_cobrancas where competencia = '2026/02' and contrato_id = (select v from ctr_t where k = 'k1')), 'pago_em', '2026-03-02', 'valor_pago', 3525.6, 'obs', 'retenção'));
select pg_temp.ok((select situacao = 'diferenca' and imposto_pct = 16 from ctr_cobrancas_v where competencia = '2026/02' and cliente = 'Park Lagos'), 'contratos: diferença e alíquota pela data');
select pg_temp.erro2($$select ctr_cobranca_salvar(jsonb_build_object('id', (select id from ctr_cobrancas where competencia = '2026/02' and contrato_id = (select v from ctr_t where k = 'k1')), 'valor', 1))$$,
  'já paga', 'contratos: cobrança paga não muda de valor');
select pg_temp.erro2($$select ctr_cobranca_excluir((select id from ctr_cobrancas where competencia = '2026/02' and contrato_id = (select v from ctr_t where k = 'k1')), 'engano no mês')$$,
  'paga não se exclui', 'contratos: cobrança paga não se exclui');
select pg_temp.erro2($$select ctr_baixa_desfazer((select id from ctr_cobrancas where competencia = '2026/02' and contrato_id = (select v from ctr_t where k = 'k1')), 'x')$$, 'motivo', 'contratos: desfazer baixa exige motivo');
select ctr_baixa_desfazer((select id from ctr_cobrancas where competencia = '2026/02' and contrato_id = (select v from ctr_t where k = 'k1')), 'lançado no mês errado');
select pg_temp.ok((select pago_em is null from ctr_cobrancas where competencia = '2026/02' and contrato_id = (select v from ctr_t where k = 'k1')), 'contratos: baixa desfeita');
-- extrato e conferência
select pg_temp.ok((ctr_extrato_importar(jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint, 'arquivo', 'nubank.ofx', 'linhas', jsonb_build_array(
    jsonb_build_object('chave', 'a1', 'fitid', 'F1', 'data', '2026-02-27', 'valor', 3600, 'descricao', 'Pix recebido FUNDO PARK LAGOS 34.147.021/0001-56'),
    jsonb_build_object('chave', 'a2', 'fitid', 'F2', 'data', '2026-11-28', 'valor', 4400, 'descricao', 'Pix recebido RIO2 POM'),
    jsonb_build_object('chave', 'a3', 'fitid', 'F3', 'data', '2026-11-28', 'valor', -50, 'descricao', 'débito'),
    jsonb_build_object('chave', 'a4', 'fitid', 'F4', 'data', '2026-11-29', 'valor', 10, 'descricao', 'rendimento'))))) ->> 'novos' = '3',
  'contratos: importa só os créditos do extrato');
select pg_temp.ok((ctr_extrato_importar(jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint, 'linhas', jsonb_build_array(jsonb_build_object('chave', 'outra', 'fitid', 'F1', 'data', '2026-02-27', 'valor', 3600))))) ->> 'repetidos' = '1',
  'contratos: o mesmo lançamento (FITID) não entra duas vezes');
select ctr_conciliar((select id from ctr_extrato where fitid = 'F1'), array[(select id from ctr_cobrancas where competencia = '2026/02' and contrato_id = (select v from ctr_t where k = 'k1'))]);
select pg_temp.ok((select situacao = 'paga' and pago_em = '2026-02-27' and extrato_id is not null from ctr_cobrancas_v where competencia = '2026/02' and cliente = 'Park Lagos'), 'contratos: crédito do extrato dá a baixa');
select pg_temp.erro2($$select ctr_conciliar((select id from ctr_extrato where fitid = 'F1'), array[(select id from ctr_cobrancas where competencia = '2026/03' and contrato_id = (select v from ctr_t where k = 'k1'))])$$,
  'já foi ligado', 'contratos: o mesmo crédito não paga duas vezes');
insert into ctr_t values ('avulsa', ctr_cobranca_avulsa(jsonb_build_object('cliente_id', (select v from ctr_t where k = 'pom'), 'vencimento', '2026-11-30', 'valor', 2200, 'descricao', 'Projeto Wi-Fi')));
select pg_temp.erro2($$select ctr_conciliar((select id from ctr_extrato where fitid = 'F2'), array[(select v from ctr_t where k = 'avulsa'), (select id from ctr_cobrancas where competencia = '2026/12' and contrato_id = (select v from ctr_t where k = 'k1'))])$$,
  'não bate', 'contratos: várias cobranças só se a soma bater');
select ctr_conciliar((select id from ctr_extrato where fitid = 'F2'), array[(select v from ctr_t where k = 'avulsa'), (select id from ctr_cobrancas where competencia = '2026/11' and contrato_id = (select v from ctr_t where k = 'k2'))]);
select pg_temp.ok((select count(*) = 2 and sum(valor_pago) = 4400 from ctr_cobrancas where extrato_id = (select id from ctr_extrato where fitid = 'F2')), 'contratos: um Pix paga duas cobranças');
select ctr_extrato_ignorar((select id from ctr_extrato where fitid = 'F4'), 'rendimento da conta');
select pg_temp.erro2($$select ctr_conciliar((select id from ctr_extrato where fitid = 'F4'), array[(select id from ctr_cobrancas where competencia = '2026/12' and contrato_id = (select v from ctr_t where k = 'k1'))])$$,
  'não é de contrato', 'contratos: crédito ignorado não dá baixa');
-- renovar, encerrar, rescindir, histórico
insert into ctr_t values ('k3', ctr_contrato_renovar((select v from ctr_t where k = 'k1'), '{"inicio":"2027-01-01","fim":"2027-12-31","valor_mensal":3800}'));
select pg_temp.ok((select situacao = 'rascunho' and valor_mensal = 3800 and anterior_id = (select v from ctr_t where k = 'k1') and local_assinatura = 'Cabo Frio' and assinante_cliente = 'Ana Lagos, CPF 111.111.111-11' from ctr_contratos where id = (select v from ctr_t where k = 'k3')),
  'contratos: renovação copia os dados com novo prazo e valor');
select pg_temp.erro2($$select ctr_contrato_renovar((select v from ctr_t where k = 'k1'), '{"inicio":"2026-06-01"}')$$, 'antes do fim', 'contratos: renovação não sobrepõe o contrato atual');
select pg_temp.erro2($$select ctr_contrato_etapa((select v from ctr_t where k = 'k2'), 'rescindido')$$, 'motivo', 'contratos: rescindir exige motivo');
select ctr_contrato_etapa((select v from ctr_t where k = 'k2'), 'rescindido', null, 'cliente pediu o fim');
select ctr_contrato_etapa((select v from ctr_t where k = 'k2'), 'voltar', null, 'rescisão lançada errado');
select pg_temp.ok((select situacao = 'gerado' and encerrado_em is null from ctr_contratos where id = (select v from ctr_t where k = 'k2')), 'contratos: voltar desfaz a rescisão');
select ctr_contrato_documento((select v from ctr_t where k = 'k1'), current_setting('ctr.nervia') || '/contratos/' || (select v from ctr_t where k = 'k1') || '/assinado.pdf', 'assinado.pdf');
select pg_temp.erro2($$select ctr_contrato_documento((select v from ctr_t where k = 'k1'), 'modelos/x.pdf')$$, 'inválido', 'contratos: PDF só na pasta do contrato');
select pg_temp.erro2($$update ctr_eventos set evento = 'x'$$, 'permission', 'contratos: a tela não altera o histórico');
reset role;
select pg_temp.erro2($$update ctr_eventos set evento = 'x'$$, 'não pode ser alterado', 'contratos: histórico do contrato é somente inclusão');
select pg_temp.ok((select count(*) = 7 from ctr_eventos where contrato_id = (select v from ctr_t where k = 'k1')), 'contratos: histórico do contrato registrado');
select pg_temp.ok((select count(*) from auditoria where acao like 'contratos_%') >= 20
  and exists (select 1 from auditoria where acao = 'contratos_conciliado' and jsonb_array_length(detalhes -> 'cobrancas') = 2)
  and exists (select 1 from auditoria where acao = 'contratos_baixa_desfeita' and detalhes ->> 'motivo' = 'lançado no mês errado')
  and exists (select 1 from auditoria where acao = 'contratos_etapa' and detalhes ->> 'etapa' = 'assinado')
  and not exists (select 1 from auditoria where acao = 'contratos_contrato_alterado' and detalhes ? 'antes' and detalhes -> 'antes' ? 'situacao'),
  'contratos: auditoria das ações (só os campos que mudaram)');
-- leitura: só a equipe
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from ctr_clientes) and (select count(*) = 0 from ctr_cobrancas_v) and (select count(*) = 0 from ctr_extrato) and (select count(*) = 0 from ctr_config) and (select count(*) = 0 from ctr_empresas),
  'contratos: quem não é da equipe não vê nada');
-- carga: só com o app vazio, conferindo os totais
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.erro2($$select ctr_carga(jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint, 'clientes', '[]'::jsonb))$$, 'empresa vazia', 'contratos: carga recusada com dados');
reset role;
truncate ctr_t;
delete from ctr_cobrancas; delete from ctr_extrato; delete from ctr_importacoes;
alter table ctr_eventos disable trigger ctr_eventos_fixo; delete from ctr_eventos; alter table ctr_eventos enable trigger ctr_eventos_fixo;
update ctr_contratos set anterior_id = null; delete from ctr_contratos; delete from ctr_clientes;
set role authenticated;
select pg_temp.erro2($$select ctr_carga('{"clientes":[{"ref":"A","apelido":"A","razao_social":"A"}],"contratos":[{"ref":"k","cliente_ref":"A","inicio":"2025-01-01","fim":"2025-12-31","valor_mensal":100,"situacao":"encerrado","historico":true}],
  "cobrancas":[{"cliente_ref":"A","contrato_ref":"k","competencia":"2025/01","vencimento":"2025-01-30","valor":100,"pago_em":"2025-01-29","valor_pago":100}],
  "conferir":{"cobrancas":1,"cobrado":100,"pago":90}}'::jsonb || jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint))$$, 'não batem', 'contratos: carga com total diferente da planilha é desfeita');
select pg_temp.ok((select count(*) = 0 from ctr_clientes), 'contratos: carga recusada não deixa nada gravado');
select pg_temp.ok((ctr_carga('{"arquivo":"ContratoDados.xlsx","impostos":[{"desde":"2024-01-01","pct":16.5}],
  "clientes":[{"ref":"A","apelido":"A","razao_social":"A","cnpj":"11.111.111/0001-11"},{"ref":"B","apelido":"B","razao_social":"B","ativo":false}],
  "contratos":[{"ref":"k","cliente_ref":"A","inicio":"2025-01-01","fim":"2025-12-31","valor_mensal":100,"situacao":"encerrado","historico":true}],
  "cobrancas":[{"cliente_ref":"A","contrato_ref":"k","competencia":"2025/01","vencimento":"2025-01-30","valor":100,"pago_em":"2025-01-29","valor_pago":100,"nf_emitida":true},
               {"cliente_ref":"A","contrato_ref":"k","competencia":"2025/01","vencimento":"2025-01-30","valor":5,"descricao":"complemento"},
               {"cliente_ref":"B","competencia":"2025/07","vencimento":"2025-07-27","valor":1500}],
  "conferir":{"cobrancas":3,"cobrado":1605,"pago":100}}'::jsonb || jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint)) ->> 'cobrancas') = '3', 'contratos: carga da planilha com conferência dos totais');
select pg_temp.ok((select situacao = 'encerrado' and encerrado_em = '2025-12-31' and historico from ctr_contratos)
  and (select count(*) = 2 from ctr_cobrancas where competencia = '2025/01'),
  'contratos: carga da planilha (contrato antigo encerrado, duas cobranças no mesmo mês, avulsa sem contrato)');
reset role;
select pg_temp.ok(exists (select 1 from auditoria where acao = 'contratos_carga' and (detalhes ->> 'cobrancas')::int = 3), 'contratos: carga registrada na auditoria');

-- ---------------- Contratos 2.0: várias empresas, papéis gestor × consulta, RLS entre empresas, arquivos por empresa
-- b = financeiro@linum (gestor da Alfa), c = outro@x (consulta da Alfa), a = equipe Nervia
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2($$select ctr_empresa_salvar('{"nome":"Intrusa"}')$$, 'Somente a equipe Nervia', 'contratos 2.0: só a equipe Nervia cadastra empresa');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select set_config('ctr.alfa', ctr_empresa_salvar('{"nome":"Alfa Engenharia","contratada_nome":"ALFA ENGENHARIA LTDA","contratada_cnpj":"12.345.678/0001-90","dia_nf":10,"foro_padrao":"Foro da Comarca de São Paulo"}')::text, false);
select pg_temp.erro2($$select ctr_empresa_salvar('{"nome":"alfa engenharia"}')$$, 'Já existe uma empresa', 'contratos 2.0: nome de empresa repetido recusado');
select pg_temp.erro2($$select ctr_membro_salvar(current_setting('ctr.alfa')::bigint, '00000000-0000-0000-0000-00000000000b', 'dono')$$, 'Papel inválido', 'contratos 2.0: papel inválido recusado');
select ctr_membro_salvar(current_setting('ctr.alfa')::bigint, '00000000-0000-0000-0000-00000000000b', 'gestor');
select ctr_membro_salvar(current_setting('ctr.alfa')::bigint, '00000000-0000-0000-0000-00000000000c', 'consulta');
select pg_temp.ok((select count(*) = 2 from app_acessos where app_id = 'contratos' and user_id in ('00000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000c')),
  'contratos 2.0: quem recebe papel ganha o app na Área do Cliente');
select pg_temp.ok((select jsonb_array_length(ctr_equipe(current_setting('ctr.alfa')::bigint)) = (select count(*) from perfis))
  and (select x ->> 'papel' = 'gestor' from jsonb_array_elements(ctr_equipe(current_setting('ctr.alfa')::bigint)) x where x ->> 'email' = 'financeiro@linum.com.br'),
  'contratos 2.0: lista de logins com o papel na empresa');
select set_config('ctr.cli_nervia', (select min(id)::text from ctr_clientes where empresa_id = current_setting('ctr.nervia')::bigint), false);
-- gestor da Alfa
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 1 and min(nome) = 'Alfa Engenharia' from ctr_empresas) and (select count(*) = 0 from ctr_clientes) and (select count(*) = 0 from ctr_cobrancas_v)
  and (select ctr_papel(current_setting('ctr.alfa')::bigint)) = 'gestor' and (select ctr_papel(current_setting('ctr.nervia')::bigint)) is null,
  'contratos 2.0: o gestor vê só a própria empresa (nada da Nervia)');
select pg_temp.erro2($$select ctr_membro_salvar(current_setting('ctr.alfa')::bigint, '00000000-0000-0000-0000-00000000000c', 'gestor')$$, 'Somente a equipe Nervia', 'contratos 2.0: gestor não define papéis');
select pg_temp.erro2($$select ctr_empresa_salvar(jsonb_build_object('id', current_setting('ctr.alfa')::bigint, 'ativo', false))$$, 'Somente a equipe Nervia', 'contratos 2.0: gestor não desativa a empresa');
select ctr_empresa_salvar(jsonb_build_object('id', current_setting('ctr.alfa')::bigint, 'contratada_endereco', 'Av. Paulista, 1000'));
select ctr_imposto_salvar(current_setting('ctr.alfa')::bigint, '2026-01-01', 11.33);
select set_config('ctr.cli_alfa', ctr_cliente_salvar(jsonb_build_object('empresa_id', current_setting('ctr.alfa')::bigint, 'apelido', 'A', 'razao_social', 'CLIENTE A DA ALFA', 'cnpj', '11.111.111/0001-11'))::text, false);
select pg_temp.ok((select count(*) = 1 from ctr_clientes), 'contratos 2.0: o mesmo nome curto e CNPJ podem existir em empresas diferentes');
select pg_temp.erro2($$select ctr_cliente_salvar(jsonb_build_object('empresa_id', current_setting('ctr.nervia')::bigint, 'apelido', 'Z', 'razao_social', 'Z'))$$, 'Somente o gestor', 'contratos 2.0: gestor de uma empresa não grava na outra');
select pg_temp.erro2($$select ctr_cliente_salvar(jsonb_build_object('id', current_setting('ctr.cli_nervia')::bigint, 'obs', 'x'))$$,
  'Somente o gestor', 'contratos 2.0: nem altera cliente da outra empresa pelo número');
select set_config('ctr.k_alfa', ctr_contrato_salvar(jsonb_build_object('cliente_id', current_setting('ctr.cli_alfa')::bigint, 'inicio', '2026-01-01', 'fim', '2026-03-31', 'valor_mensal', 1000, 'parcela_extra', false))::text, false);
select ctr_contrato_etapa(current_setting('ctr.k_alfa')::bigint, 'gerado', '2026-01-01');
select pg_temp.ok(ctr_cobrancas_gerar(current_setting('ctr.k_alfa')::bigint) = 3, 'contratos 2.0: gestor cria contrato e cobranças na própria empresa');
select pg_temp.ok((select count(*) = 3 and bool_and(imposto_pct = 11.33 or pago_em is null) and bool_and(nf_prazo = make_date(left(competencia, 4)::int, right(competencia, 2)::int, 10)) from ctr_cobrancas_v),
  'contratos 2.0: alíquota e dia da NF da própria empresa');
select pg_temp.erro2($$select ctr_contrato_salvar(jsonb_build_object('cliente_id', current_setting('ctr.cli_nervia')::bigint, 'inicio', '2026-01-01', 'valor_mensal', 1))$$,
  'Somente o gestor', 'contratos 2.0: não cria contrato para cliente da outra empresa');
select pg_temp.erro2($$select ctr_carga(jsonb_build_object('empresa_id', current_setting('ctr.alfa')::bigint, 'clientes', '[]'::jsonb))$$, 'empresa vazia', 'contratos 2.0: carga só com a empresa vazia');
-- arquivos: pasta da empresa
insert into storage.objects (bucket_id, name) values ('ctr-arquivos', current_setting('ctr.alfa') || '/modelos/1.docx');
select pg_temp.erro2($$insert into storage.objects (bucket_id, name) values ('ctr-arquivos', current_setting('ctr.nervia') || '/modelos/2.docx')$$, 'row-level security', 'contratos 2.0: não envia arquivo na pasta de outra empresa');
select pg_temp.erro2($$insert into storage.objects (bucket_id, name) values ('ctr-arquivos', 'modelos/3.docx')$$, 'row-level security', 'contratos 2.0: arquivo novo só dentro da pasta da empresa');
select pg_temp.erro2($$select ctr_modelo_salvar(jsonb_build_object('empresa_id', current_setting('ctr.alfa')::bigint, 'nome', 'm', 'caminho', current_setting('ctr.nervia') || '/modelos/1.docx'))$$,
  'inválido', 'contratos 2.0: modelo só na pasta da própria empresa');
select ctr_modelo_salvar(jsonb_build_object('empresa_id', current_setting('ctr.alfa')::bigint, 'nome', 'Modelo Alfa.docx', 'caminho', current_setting('ctr.alfa') || '/modelos/1.docx', 'campos', '["CTTNOME"]'::jsonb));
reset role;
insert into storage.objects (bucket_id, name) values ('ctr-arquivos', 'modelos/antigo.docx'), ('ctr-arquivos', current_setting('ctr.nervia') || '/modelos/n.docx');
insert into ctr_modelos (empresa_id, nome, caminho, padrao) values (current_setting('ctr.nervia')::bigint, 'antigo', 'modelos/antigo.docx', true);
set role authenticated;
select pg_temp.ok((select count(*) = 1 from storage.objects where bucket_id = 'ctr-arquivos') and (select count(*) = 1 from ctr_modelos),
  'contratos 2.0: gestor lê só os arquivos e modelos da própria empresa');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.ok((select count(*) = 3 from storage.objects where bucket_id = 'ctr-arquivos'), 'contratos 2.0: a equipe Nervia lê todos os arquivos (inclusive os da 1.x)');
-- consulta da Alfa: lê, não grava
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 1 from ctr_clientes) and (select count(*) = 3 from ctr_cobrancas_v) and (select count(*) = 1 from ctr_empresas)
  and (select ctr_papel(current_setting('ctr.alfa')::bigint)) = 'consulta', 'contratos 2.0: consulta lê a empresa');
select pg_temp.erro2($$select ctr_cliente_salvar(jsonb_build_object('id', current_setting('ctr.cli_alfa')::bigint, 'obs', 'x'))$$, 'só de consulta', 'contratos 2.0: consulta não altera cliente');
select pg_temp.erro2($$select ctr_baixa(jsonb_build_object('id', (select min(id) from ctr_cobrancas), 'pago_em', '2026-01-30', 'valor_pago', 1000))$$, 'só de consulta', 'contratos 2.0: consulta não dá baixa');
select pg_temp.erro2($$select ctr_nf_marcar(jsonb_build_object('ids', (select jsonb_agg(id) from ctr_cobrancas)))$$, 'só de consulta', 'contratos 2.0: consulta não marca NF');
select pg_temp.erro2($$insert into storage.objects (bucket_id, name) values ('ctr-arquivos', current_setting('ctr.alfa') || '/modelos/9.docx')$$, 'row-level security', 'contratos 2.0: consulta não envia arquivo');
-- equipe Nervia: lote de NF não mistura empresas; desativar a empresa tira o acesso; retirar o papel tira o app
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.erro2($$select ctr_nf_marcar(jsonb_build_object('ids', (select jsonb_agg(id) from ctr_cobrancas)))$$, 'uma empresa só', 'contratos 2.0: NF em lote só de uma empresa');
select ctr_empresa_salvar(jsonb_build_object('id', current_setting('ctr.alfa')::bigint, 'ativo', false));
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 0 from ctr_empresas) and (select count(*) = 0 from ctr_clientes), 'contratos 2.0: empresa desativada some para os membros');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select ctr_empresa_salvar(jsonb_build_object('id', current_setting('ctr.alfa')::bigint, 'ativo', true));
select ctr_membro_salvar(current_setting('ctr.alfa')::bigint, '00000000-0000-0000-0000-00000000000c', '');
select pg_temp.ok(not exists (select 1 from ctr_membros where user_id = '00000000-0000-0000-0000-00000000000c')
  and not exists (select 1 from app_acessos where app_id = 'contratos' and user_id = '00000000-0000-0000-0000-00000000000c')
  and exists (select 1 from app_acessos where app_id = 'contratos' and user_id = '00000000-0000-0000-0000-00000000000b'), 'contratos 2.0: retirar o último papel tira o app');
reset role;
select pg_temp.ok(exists (select 1 from auditoria where acao = 'contratos_membro_definido' and detalhes ->> 'papel' = 'gestor' and detalhes ->> 'empresa' = 'Alfa Engenharia')
  and exists (select 1 from auditoria where acao = 'contratos_membro_retirado' and detalhes ->> 'papel_antes' = 'consulta')
  and exists (select 1 from auditoria where acao = 'contratos_empresa_criada' and detalhes ->> 'empresa' = 'Alfa Engenharia')
  and exists (select 1 from auditoria where acao = 'contratos_cliente_criado' and email = 'financeiro@linum.com.br' and (detalhes ->> 'empresa_id')::bigint = current_setting('ctr.alfa')::bigint)
  and exists (select 1 from auditoria where acao = 'contratos_empresa_alterada' and detalhes -> 'depois' ->> 'ativo' = 'false'),
  'contratos 2.0: auditoria com a empresa no detalhe (empresas, papéis e ações do gestor)');

-- ================================================================ propostas (link + código, sem login)
reset role;
reset request.headers;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
set role authenticated;
create temp table if not exists prop_ids (k text primary key, v text);
grant all on prop_ids to anon, authenticated;
insert into prop_ids select 'p1', prop_salvar(jsonb_build_object('prospect', 'Harmonia do Corpo', 'contato', 'Dra. Deborah', 'whatsapp', '(21) 98235-3913',
  'titulo', 'Site com agendamento online', 'valida_ate', (now() at time zone 'America/Sao_Paulo')::date + 15, 'obs', 'nota interna',
  'conteudo', '{"incluido":[{"t":"Site completo","d":"pronto para celular"},{"t":"  "}],"precisamos":["CREFITO","",{"t":"Fotos"}],"investimento":[{"t":"Criação","d":"único","v":"R$ 1.000"}],"condicoes":"Pix"}'::jsonb))::text;
select pg_temp.ok((select numero like extract(year from now())::int || '-%' and situacao = 'rascunho' and codigo ~ '^[0-9]{6}$' and link ~ '^[a-f0-9]{12}$'
  and jsonb_array_length(conteudo -> 'incluido') = 1 and conteudo -> 'precisamos' = '["CREFITO","Fotos"]'::jsonb
  and conteudo -> 'investimento' -> 0 ->> 'v' = 'R$ 1.000' from prop_propostas), 'propostas: criada como rascunho, com link, código e conteúdo limpo');
select pg_temp.erro2($$select prop_salvar('{"prospect":"X","titulo":"Teste","valida_ate":"2020-01-01"}')$$, 'hoje ou depois', 'propostas: validade no passado é recusada');
select pg_temp.erro2($$select prop_salvar('{"prospect":"Y","titulo":"Teste"}')$$, 'até quando', 'propostas: validade obrigatória');
-- cliente não monta proposta nem lê
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2($$select prop_salvar('{"prospect":"Z","titulo":"Teste","valida_ate":"2099-01-01"}')$$, 'equipe Nervia', 'propostas: cliente não monta proposta');
select pg_temp.ok((select count(*) = 0 from prop_propostas) and (select count(*) = 0 from prop_eventos), 'propostas: cliente não lê propostas nem histórico');
-- prospect: rascunho não abre
reset request.jwt.claim.sub;
set role anon;
set request.headers = '{"x-forwarded-for":"200.1.2.3","user-agent":"Teste/1.0"}';
select pg_temp.erro2('select * from prop_propostas', 'permission', 'propostas: anônimo não lê a tabela');
reset role;
select pg_temp.ok((prop_ler((select link from prop_propostas), (select codigo from prop_propostas)) ->> 'erro') like '%não está disponível%', 'propostas: rascunho não abre pelo link');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
set role authenticated;
-- prévia da equipe Nervia: abre o rascunho, sem contar visita nem gravar histórico
select pg_temp.ok((select (prop_previa(link) ->> 'ok')::boolean and prop_previa(link) ->> 'situacao_real' = 'rascunho'
  and prop_previa(link) #>> '{proposta,prospect}' = 'Harmonia do Corpo' and prop_previa(upper(link)) ->> 'ok' = 'true' from prop_propostas), 'propostas: prévia da equipe abre o rascunho');
select pg_temp.ok((select visualizacoes = 0 and ultima_visita is null from prop_propostas)
  and not exists (select 1 from prop_eventos where tipo = 'visualizada'), 'propostas: prévia não conta visita nem grava histórico');
select pg_temp.ok(prop_previa('000000000000') ->> 'erro' like '%não encontrada%', 'propostas: prévia de link inexistente avisa');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2($$select prop_previa('000000000000')$$, 'equipe Nervia', 'propostas: cliente não usa a prévia');
reset request.jwt.claim.sub;
set role anon;
select pg_temp.erro2($$select prop_previa('000000000000')$$, 'permission', 'propostas: anônimo não usa a prévia');
reset role;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
set role authenticated;
select prop_acao((select id from prop_propostas), 'enviada');
reset role;
create temp table prop_cred as select link, codigo from prop_propostas;
grant select on prop_cred to anon;
reset request.jwt.claim.sub;
set role anon;
select pg_temp.ok((select prop_ler(link, codigo) -> 'proposta' ->> 'titulo' = 'Site com agendamento online'
  and not (prop_ler(link, codigo) -> 'proposta') ? 'codigo' and not (prop_ler(link, codigo) -> 'proposta') ? 'obs'
  and not (prop_ler(link, codigo) -> 'proposta') ? 'whatsapp' from prop_cred), 'propostas: link + código abre a proposta (sem código, telefone nem nota interna)');
select pg_temp.ok((select prop_ler(link, '000000') ->> 'erro' like 'Código incorreto%' from prop_cred), 'propostas: código errado não abre');
select pg_temp.ok((select prop_ler('zzz', codigo) ->> 'erro' like 'Link inválido%' from prop_cred), 'propostas: link malformado');
select pg_temp.ok((select prop_responder(link, codigo, 'ajuste', 'Deborah', '') ->> 'erro' like '%o que você gostaria%' from prop_cred), 'propostas: ajuste exige o que mudar');
select pg_temp.ok((select prop_responder(link, codigo, 'aprovar', ' ') ->> 'erro' = 'Informe o seu nome.' from prop_cred), 'propostas: resposta exige o nome');
select pg_temp.ok((select prop_responder(link, codigo, 'ajuste', 'Deborah', 'Trocar a foto do topo') ->> 'situacao' = 'ajuste' from prop_cred), 'propostas: prospect pede ajuste');
reset role;
select pg_temp.ok((select situacao = 'ajuste' and resposta_nome = 'Deborah' and visualizacoes = 1 and primeira_visita is not null from prop_propostas)
  and exists (select 1 from auditoria where acao = 'proposta_ajuste' and papel = 'sistema' and ip = '200.1.2.3' and nome like 'Deborah%')
  and exists (select 1 from auditoria where acao = 'proposta_visualizada')
  and (select count(*) = 1 from prop_eventos where tipo = 'visualizada'), 'propostas: visita conta uma vez em 30 min; ajuste no histórico e na auditoria com IP');
-- nova versão volta a "enviada"; aprovar; depois de aprovada não muda
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
set role authenticated;
select prop_salvar(jsonb_build_object('id', (select id from prop_propostas), 'resumo', 'Com a foto nova'));
select pg_temp.ok((select situacao = 'enviada' and versao = 2 and resumo = 'Com a foto nova' and conteudo -> 'precisamos' = '["CREFITO","Fotos"]'::jsonb from prop_propostas),
  'propostas: editar depois do ajuste = versão 2, volta a enviada, conteúdo mantido');
reset role;
reset request.jwt.claim.sub;
set role anon;
select pg_temp.ok((select prop_responder(link, codigo, 'aprovar', 'Deborah Gleichman') ->> 'situacao' = 'aprovada' from prop_cred), 'propostas: prospect aprova');
select pg_temp.ok((select prop_responder(link, codigo, 'ajuste', 'Deborah', 'mais uma coisa') ->> 'erro' like '%já foi respondida%' from prop_cred), 'propostas: aprovada não aceita outra resposta');
select pg_temp.ok((select prop_ler(link, codigo) -> 'proposta' ->> 'situacao' = 'aprovada' from prop_cred), 'propostas: prospect continua vendo a proposta aprovada');
reset role;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
set role authenticated;
select pg_temp.erro2($$select prop_salvar(jsonb_build_object('id', (select id from prop_propostas), 'resumo', 'x'))$$, 'aprovada', 'propostas: aprovada não se altera');
select pg_temp.erro2($$select prop_acao((select id from prop_propostas), 'cancelar', 'x')$$, 'motivo', 'propostas: cancelar exige motivo');
select prop_acao((select id from prop_propostas), 'cliente');
select pg_temp.ok((select situacao = 'cliente' from prop_propostas), 'propostas: aprovada vira cliente');
select pg_temp.erro2($$delete from prop_propostas$$, 'permission', 'propostas: tela não apaga proposta');
reset role;
select pg_temp.erro2($$delete from prop_propostas$$, 'não se apaga', 'propostas: proposta não se apaga nem pelo banco');
select pg_temp.erro2($$update prop_eventos set texto = 'x'$$, 'somente inclusão', 'propostas: histórico somente inclusão');
-- limite de tentativas: 5 códigos errados no mesmo link em 15 min bloqueiam (inclusive o certo)
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
set role authenticated;
insert into prop_ids select 'p2', (prop_salvar(jsonb_build_object('prospect', 'Padaria', 'titulo', 'Site', 'valida_ate', '2099-01-01')) ->> 'id');
select prop_acao((select v::bigint from prop_ids where k = 'p2'), 'enviada');
reset role;
truncate prop_cred; insert into prop_cred select link, codigo from prop_propostas where id = (select v::bigint from prop_ids where k = 'p2');
reset request.jwt.claim.sub;
set role anon;
set request.headers = '{"x-forwarded-for":"200.9.9.9"}';
select prop_ler(link, '111111') from prop_cred, generate_series(1, 5);
select pg_temp.ok((select prop_ler(link, codigo) ->> 'erro' like 'Muitas tentativas%' from prop_cred), 'propostas: 5 códigos errados em 15 min bloqueiam o link');
reset role;
delete from prop_tentativas;
-- trocar o código: o antigo deixa de valer; vencida abre sem resposta
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
set role authenticated;
select prop_acao((select v::bigint from prop_ids where k = 'p2'), 'novo_codigo');
reset role;
select pg_temp.ok((select prop_ler(c.link, c.codigo) ->> 'erro' like 'Código incorreto%' from prop_cred c), 'propostas: novo código invalida o anterior');
update prop_propostas set valida_ate = current_date - 2 where id = (select v::bigint from prop_ids where k = 'p2');
select pg_temp.ok((select (prop_ler(link, codigo) -> 'proposta' ->> 'vencida')::boolean and prop_responder(link, codigo, 'aprovar', 'Ana') ->> 'erro' like '%venceu%'
  from prop_propostas where id = (select v::bigint from prop_ids where k = 'p2')), 'propostas: vencida abre só para leitura');
-- vitrine pública
set role anon;
select pg_temp.ok((select count(*) > 0 from apps_vitrine_publica()) and not exists (select 1 from apps_vitrine_publica() where situacao = 'oculto')
  and exists (select 1 from apps_vitrine_publica() where id = 'site-negocios'), 'vitrine pública: anônimo vê os produtos fora de "oculto"');
reset role;
reset request.headers;
reset request.jwt.claim.sub;
-- ================================================================ NVPlayer (nv_): resumo de uso vindo do app
set role anon;
set request.headers = '{"x-forwarded-for":"200.1.2.3","cf-ipcountry":"BR"}';
select pg_temp.ok((select (nv_sinal(jsonb_build_object('id', 'nao-e-uuid')) ->> 'ok')::boolean) = false, 'nvplayer: id inválido é recusado');
select pg_temp.ok((select (nv_sinal(jsonb_build_object(
  'id', '11111111-2222-3333-4444-555555555555', 'modelo', 'Amazon AFTKM', 'android', '11', 'versao', '2.12', 'codigo', 14,
  'lista', jsonb_build_object('tipo', 'xtream', 'servidor', 'http://p.exemplo.gy', 'usuario', 'marco', 'status', 'Active',
                              'validade', (extract(epoch from now() + interval '20 hours') * 1000)::bigint, 'telas', '2', 'canais', 1500),
  'assistindo', jsonb_build_object('nome', 'Globo RJ', 'tipo', 'vivo', 'grupo', 'Abertos', 'desde', (extract(epoch from now()) * 1000)::bigint),
  'rede', jsonb_build_object('dns', 'Google', 'bloqueio', true, 'ip', '104.20.5.6'),
  'problemas', jsonb_build_array('19/11 10:00  Globo RJ: a imagem parou; reconectado sozinho'),
  'sessoes', jsonb_build_array(
     jsonb_build_object('dia', (now() at time zone 'America/Sao_Paulo')::date, 'tipo', 'vivo', 'nome', 'Globo RJ', 'grupo', 'Abertos', 's', 1800, 'vezes', 2),
     jsonb_build_object('dia', (now() at time zone 'America/Sao_Paulo')::date, 'tipo', 'filme', 'nome', 'Filme X', 's', 5400),
     jsonb_build_object('dia', '2001-01-01', 'tipo', 'vivo', 'nome', 'Velho', 's', 100),
     jsonb_build_object('dia', (now() at time zone 'America/Sao_Paulo')::date, 'tipo', 'outro', 'nome', 'X', 's', 100))
)) ->> 'gravados')::int = 2), 'nvplayer: grava o resumo e ignora dia antigo e tipo estranho');
reset role;
select pg_temp.ok((select rede_dns = 'Google' and rede_bloqueio = true and rede_servidor_ip = '104.20.5.6'
  from nv_aparelhos where id = '11111111-2222-3333-4444-555555555555'), 'nvplayer: diagnóstico de rede gravado (DNS, possível bloqueio, IP)');
set role anon;
select pg_temp.ok((select (nv_sinal(jsonb_build_object('id', '11111111-2222-3333-4444-555555555555')) ->> 'cedo')::boolean), 'nvplayer: 1 resumo a cada 20 s por aparelho');
select pg_temp.ok(not exists (select 1 from information_schema.role_table_grants where grantee = 'anon' and table_name like 'nv\_%'), 'nvplayer: anônimo não lê nem grava as tabelas');
reset role;
reset request.headers;
update nv_aparelhos set ultimo_sinal = now() - interval '1 minute';
set role anon;
set request.headers = '{"x-forwarded-for":"200.1.2.3"}';
select nv_sinal(jsonb_build_object('id', '11111111-2222-3333-4444-555555555555',
  'sessoes', jsonb_build_array(jsonb_build_object('dia', (now() at time zone 'America/Sao_Paulo')::date, 'tipo', 'vivo', 'nome', 'Globo RJ', 's', 600))));
reset role;
select pg_temp.ok((select segundos = 2400 and vezes = 3 from nv_assistido where nome = 'Globo RJ'), 'nvplayer: o mesmo canal no mesmo dia soma');
reset request.headers;
select pg_temp.ok((select ip = '200.1.2.3' and lista_usuario is null from nv_aparelhos), 'nvplayer: IP gravado; resumo sem lista limpa os dados da lista');
-- leitura: só a equipe Nervia
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
set role authenticated;
select pg_temp.ok((select count(*) = 0 from nv_aparelhos) and (select count(*) = 0 from nv_assistido), 'nvplayer: cliente não vê nada');
select pg_temp.erro($$select nv_aparelho_apelido('11111111-2222-3333-4444-555555555555', 'TV sala')$$, 'Somente a equipe', 'nvplayer: cliente não renomeia');
reset role;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
set role authenticated;
select nv_aparelho_apelido('11111111-2222-3333-4444-555555555555', 'TV sala');
select pg_temp.ok((select apelido = 'TV sala' from nv_aparelhos) and (select count(*) = 2 from nv_assistido), 'nvplayer: equipe Nervia lê e renomeia');
select nv_aparelho_excluir('11111111-2222-3333-4444-555555555555');
reset role;
select pg_temp.ok(not exists (select 1 from nv_assistido) and exists (select 1 from auditoria where acao = 'nvplayer_aparelho_excluido'), 'nvplayer: excluir leva o histórico e fica na auditoria');

-- licença: dias de teste, liberar, isento (pedido do Marco em 27/11/2026; o app só avisa, não bloqueia)
set role authenticated;  -- admin 0000...000a ainda no request.jwt.claim.sub
select nv_config_salvar(10);
reset role;
set role anon;
set request.headers = '{"x-forwarded-for":"200.9.9.9"}';
select pg_temp.ok((select ((nv_sinal(jsonb_build_object('id','22222222-3333-4444-5555-666666666666')) -> 'licenca' ->> 'em_teste')::boolean)), 'nvplayer licença: aparelho novo entra em teste');
reset role; reset request.headers;
select pg_temp.ok((select em_teste and not isento and valida_ate = (now() at time zone 'America/Sao_Paulo')::date - 1 + 10 and codigo ~ '^[A-Z2-9]{5}$'
  from nv_aparelhos where id = '22222222-3333-4444-5555-666666666666'), 'nvplayer licença: teste de 10 dias e código curto');
-- liberar por dias (em teste = em dia, continua do fim do teste)
set role authenticated;
select nv_licenca_liberar(array['22222222-3333-4444-5555-666666666666']::uuid[], 30, null, 49.90, 'pix março');
reset role;
select pg_temp.ok((select not em_teste and not isento and valida_ate = (now() at time zone 'America/Sao_Paulo')::date - 1 + 10 + 30
  from nv_aparelhos where id = '22222222-3333-4444-5555-666666666666')
  and exists (select 1 from nv_licenca_hist where acao = 'liberado' and valor = 49.90)
  and exists (select 1 from auditoria where acao = 'nvplayer_licenca_liberada'), 'nvplayer licença: liberar 30 dias soma ao fim do teste, grava extrato e auditoria');
-- liberar por data exata
set role authenticated;
select nv_licenca_liberar(array['22222222-3333-4444-5555-666666666666']::uuid[], null, (now() at time zone 'America/Sao_Paulo')::date + 90, null, '');
reset role;
select pg_temp.ok((select valida_ate = (now() at time zone 'America/Sao_Paulo')::date + 90 from nv_aparelhos where id = '22222222-3333-4444-5555-666666666666'), 'nvplayer licença: liberar por data exata');
-- isento (amigo): nunca vence
set role authenticated;
select nv_licenca_isento('22222222-3333-4444-5555-666666666666', true, 'amigo');
reset role;
select pg_temp.ok((select isento from nv_aparelhos where id = '22222222-3333-4444-5555-666666666666'), 'nvplayer licença: liberado de graça (isento)');
-- cliente comum não libera nem muda a configuração
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
set role authenticated;
select pg_temp.erro($$select nv_licenca_liberar(array['22222222-3333-4444-5555-666666666666']::uuid[], 7, null, null, '')$$, 'Somente a equipe', 'nvplayer licença: cliente não libera');
select pg_temp.erro($$select nv_config_salvar(5)$$, 'Somente a equipe', 'nvplayer licença: cliente não muda os dias de teste');
reset role;
select pg_temp.erro($$update nv_licenca_hist set valor = 0 where acao = 'liberado'$$, 'somente inclusão', 'nvplayer licença: extrato não se altera');
select pg_temp.ok(not exists (select 1 from information_schema.role_table_grants where grantee = 'anon' and table_name in ('nv_config','nv_licenca_hist')), 'nvplayer licença: anônimo não lê config nem extrato');
delete from nv_aparelhos where id = '22222222-3333-4444-5555-666666666666';
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
reset request.jwt.claim.sub;
-- ================================================================ NVPlayer servidores (nv_servidores, lista do painel)
set role anon;
select pg_temp.ok((nv_servidores_publicos() -> 'servidores' ->> 0) = 'http://p.urldata.gy', 'nvplayer servidores: app (anon) lê a lista; começa com o endereço do nvplayer.json');
select pg_temp.ok(not exists (select 1 from information_schema.role_table_grants where grantee = 'anon' and table_name = 'nv_servidores'), 'nvplayer servidores: anon não lê a tabela direto');
reset role;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
set role authenticated;
select pg_temp.ok((select count(*) = 0 from nv_servidores), 'nvplayer servidores: cliente não vê a tabela');
select pg_temp.erro($$select nv_servidores_salvar('["http://x.gy"]'::jsonb)$$, 'Somente a equipe', 'nvplayer servidores: cliente não salva');
reset role;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
set role authenticated;
select nv_servidores_salvar('["servidor-a.gy:8080/", "http://servidor-a.gy:8080", "http://servidor-b.gy", ""]'::jsonb);
select pg_temp.ok((select count(*) = 2 from nv_servidores) and (select endereco = 'http://servidor-a.gy:8080' from nv_servidores where ordem = 1)
  and (select endereco = 'http://servidor-b.gy' from nv_servidores where ordem = 2), 'nvplayer servidores: equipe salva, completa http://, tira / final e repetido, mantém a ordem');
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'nvplayer_servidores'), 'nvplayer servidores: salvar grava auditoria');
select pg_temp.erro($$select nv_servidores_salvar('[]'::jsonb)$$, 'ao menos um', 'nvplayer servidores: lista vazia recusada');
reset role;
set role anon;
select pg_temp.ok((nv_servidores_publicos() -> 'servidores' ->> 0) = 'http://servidor-a.gy:8080', 'nvplayer servidores: o app passa a ver a lista nova');
reset role;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- Buscador 1.9: avisos por e-mail (nf_avisos)
reset role;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000a0001', 'av-cliente@x.com'),
  ('00000000-0000-0000-0000-0000000a0002', 'av-sem-app@x.com'),
  ('00000000-0000-0000-0000-0000000a0003', 'av-desligou@x.com');
insert into nf_empresas (cnpj, nome, cert_validade) values
  ('77777777000177', 'Aviso Ltda', now() + interval '14 days'),
  ('77777777000178', 'Aviso Longe', now() + interval '200 days');
insert into nf_acessos values ('00000000-0000-0000-0000-0000000a0001', '77777777000177'),
  ('00000000-0000-0000-0000-0000000a0002', '77777777000177'), ('00000000-0000-0000-0000-0000000a0003', '77777777000177');
insert into app_acessos values ('00000000-0000-0000-0000-0000000a0001', 'notas'), ('00000000-0000-0000-0000-0000000a0003', 'painel-nf');

set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000a0001');
select nf_avisos_salvar(null, true, true);
select pg_temp.ok((select resumo and certificado and resumo_ate is not null from nf_avisos where user_id = '00000000-0000-0000-0000-0000000a0001'), 'avisos: cliente liga o próprio resumo');
do $$ begin
  perform nf_avisos_salvar('00000000-0000-0000-0000-0000000a0003', true, true);
  raise exception 'devia recusar';
exception when others then
  if sqlerrm not like 'Somente a equipe Nervia%' then raise; end if;
end $$;
select pg_temp.ok(true, 'avisos: cliente não altera os avisos de outro login');
select pg_temp.ok((select count(*) = 1 from nf_avisos), 'avisos: cliente lê só os próprios avisos');
select pg_temp.como('00000000-0000-0000-0000-0000000a0003');
select nf_avisos_salvar(null, false, false);
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select nf_avisos_salvar('00000000-0000-0000-0000-0000000a0002', true, true);
select pg_temp.ok((select count(*) >= 3 from nf_avisos), 'avisos: equipe Nervia lê e altera os de todos');
reset role;
select pg_temp.ok((select count(*) = 3 from auditoria where acao = 'nf_avisos_alterados'), 'avisos: cada mudança grava auditoria');
do $$ begin
  set local role authenticated;
  perform nf_avisos_pendentes();
  raise exception 'devia recusar';
exception when insufficient_privilege then null;
end $$;
select pg_temp.ok(true, 'avisos: tela não lê a fila');

-- notas novas depois de ligar o resumo
set role service_role;
select nf_gravar_nota('77777777000177', 'NFE', '{"chave":"AV1","emit_cnpj":"999","emit_nome":"FORN <A>","data_emissao":"2026-11-18T10:00:00-03:00","valor":100,"completo":false,"numero":"5"}', 1, null);
select nf_gravar_nota('77777777000177', 'NFSE', '{"chave":"AV2","emit_cnpj":"77777777000177","emit_nome":"AVISO","dest_nome":"CLIENTE B","data_emissao":"2026-11-18T11:00:00-03:00","valor":50,"completo":true,"numero":"9"}', 2, null);
select nf_gravar_nota('77777777000178', 'NFSE', '{"chave":"AV3","emit_cnpj":"1","emit_nome":"OUTRA","valor":7,"completo":true}', 3, null);
create temp table av_p as select nf_avisos_pendentes(now() + interval '1 minute') j;
grant select on av_p to service_role;
select pg_temp.ok((select (r ->> 'total')::int = 2 and jsonb_array_length(r -> 'notas') = 2 and jsonb_array_length(r -> 'totais') = 2
   from av_p, jsonb_array_elements(j -> 'resumos') r where r ->> 'email' = 'av-cliente@x.com'), 'avisos: resumo traz as notas novas da empresa do login (recebida e emitida)');
select pg_temp.ok((select (x ->> 'parte') = 'CLIENTE B' from av_p, jsonb_array_elements(j -> 'resumos') r, jsonb_array_elements(r -> 'notas') x
   where r ->> 'email' = 'av-cliente@x.com' and x ->> 'papel' = 'emitida'), 'avisos: na emitida, a outra parte é o cliente');
select pg_temp.ok(not exists (select 1 from av_p, jsonb_array_elements(j -> 'resumos') r where r ->> 'email' in ('av-sem-app@x.com', 'av-desligou@x.com')),
  'avisos: sem o Buscador/Painel liberado ou com o resumo desligado, não recebe');
select pg_temp.ok(not exists (select 1 from av_p, jsonb_array_elements(j -> 'resumos') r, jsonb_array_elements(r -> 'notas') x
   where r ->> 'email' = 'av-cliente@x.com' and x ->> 'cnpj' = '77777777000178'), 'avisos: empresa que o login não vê fica fora');
select pg_temp.ok((select (c ->> 'etapa')::int = 15 and (c ->> 'faltam')::int = 14 and c -> 'emails' ? 'av-cliente@x.com' and c -> 'emails' ? 'marco@nervia.com.br'
     and not c -> 'emails' ? 'av-desligou@x.com' and not c -> 'emails' ? 'av-sem-app@x.com'
   from av_p, jsonb_array_elements(j -> 'certificados') c where c ->> 'cnpj' = '77777777000177'), 'avisos: certificado com 14 dias = etapa 15, para a Nervia e quem vê (menos quem desligou)');
select pg_temp.ok(not exists (select 1 from av_p, jsonb_array_elements(j -> 'certificados') c where c ->> 'cnpj' = '77777777000178'), 'avisos: certificado longe do vencimento não avisa');
select nf_resumo_marcar('00000000-0000-0000-0000-0000000a0001', now() + interval '1 minute');
select nf_cert_aviso_marcar('77777777000177', (select cert_validade from nf_empresas where cnpj = '77777777000177'), 15);
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(nf_avisos_pendentes(now() + interval '1 minute') -> 'resumos') r where r ->> 'email' = 'av-cliente@x.com'),
  'avisos: depois de marcado, o resumo não repete');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(nf_avisos_pendentes(now() + interval '1 minute') -> 'certificados') c where c ->> 'cnpj' = '77777777000177'),
  'avisos: etapa do certificado já avisada não repete');
select pg_temp.ok(exists (select 1 from jsonb_array_elements(nf_avisos_pendentes(now() + interval '8 days') -> 'certificados') c
   where c ->> 'cnpj' = '77777777000177' and (c ->> 'etapa')::int = 7), 'avisos: na semana do vencimento, nova etapa (7 dias)');
select pg_temp.ok(exists (select 1 from jsonb_array_elements(nf_avisos_pendentes(now() + interval '15 days') -> 'certificados') c
   where c ->> 'cnpj' = '77777777000177' and (c ->> 'etapa')::int = 0 and (c ->> 'faltam')::int = 0), 'avisos: vencido = etapa 0');
reset role;
reset request.jwt.claim.sub;

-- ================================================================ Mídia Indoor: créditos de dias de uso por TV (2.5)
reset role;
insert into mi_contas (id, nome) values ('40000000-0000-0000-0000-0000000000c1', 'Créditos A');
insert into mi_acessos values ('00000000-0000-0000-0000-00000000000b', '40000000-0000-0000-0000-0000000000c1');
insert into mi_telas (id, conta_id, nome, token_hash) values
  ('41000000-0000-0000-0000-0000000000c1', '40000000-0000-0000-0000-0000000000c1', 'TV 1', 'hc1'),
  ('41000000-0000-0000-0000-0000000000c2', '40000000-0000-0000-0000-0000000000c1', 'TV 2', 'hc2'),
  ('41000000-0000-0000-0000-0000000000c3', '40000000-0000-0000-0000-000000000002', 'TV de outra conta', 'hc3');
select pg_temp.ok((select not isenta and valida_ate is null from mi_telas where id = '41000000-0000-0000-0000-0000000000c1'), 'creditos: TV nova começa sem dias e cobrada');
select pg_temp.ok((select tolerancia_dias = 3 from mi_contas where id = '40000000-0000-0000-0000-0000000000c1'), 'creditos: tolerância padrão de 3 dias');
set role service_role;
select pg_temp.ok(mi_tela_pausada('41000000-0000-0000-0000-0000000000c1') and (mi_tv_liberacao('41000000-0000-0000-0000-0000000000c1') ->> 'pausada')::boolean,
  'creditos: TV sem dias fica pausada');
reset role;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2('select mi_creditos_adicionar(''{"telas":["41000000-0000-0000-0000-0000000000c1"],"dias":30}'')', 'equipe Nervia', 'creditos: cliente não põe dias');
select pg_temp.erro2('select mi_tela_isenta(''41000000-0000-0000-0000-0000000000c1'', true, ''cortesia'')', 'equipe Nervia', 'creditos: cliente não isenta TV');
select pg_temp.erro2('select mi_conta_tolerancia(''40000000-0000-0000-0000-0000000000c1'', 30)', 'equipe Nervia', 'creditos: cliente não muda a tolerância');
select pg_temp.erro2('update mi_telas set valida_ate = ''2099-01-01''', 'permission', 'creditos: tela não grava a data direto');
select pg_temp.erro2('select * from mi_creditos', 'permission', 'creditos: extrato só pela função');
select pg_temp.erro2('select mi_tv_liberacao(''41000000-0000-0000-0000-0000000000c1'')', 'permission', 'creditos: tela não chama a função da TV');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.erro2('select mi_creditos_adicionar(''{"telas":["41000000-0000-0000-0000-0000000000c1","41000000-0000-0000-0000-0000000000c3"],"dias":30}'')', 'um cliente só', 'creditos: um lote é de um cliente só');
select pg_temp.erro2('select mi_creditos_adicionar(''{"telas":["41000000-0000-0000-0000-0000000000c1"],"dias":0}'')', 'vai de 1', 'creditos: zero dias é recusado');
select pg_temp.erro2('select mi_creditos_adicionar(''{"telas":["41000000-0000-0000-0000-0000000000c1"],"dias":-5,"obs":"erro de digitação"}'')', 'não tem dias', 'creditos: não tira dias de TV sem dias');
select pg_temp.ok((mi_creditos_adicionar('{"telas":["41000000-0000-0000-0000-0000000000c1","41000000-0000-0000-0000-0000000000c2"],"dias":30,"valor":"99.80","obs":"Pix"}') ->> 'telas')::int = 2,
  'creditos: Nervia põe 30 dias em duas TVs de uma vez');
select pg_temp.ok((select bool_and(valida_ate = mi_hoje() + 29) from mi_telas where conta_id = '40000000-0000-0000-0000-0000000000c1'), 'creditos: TV sem dias conta a partir de hoje (30 dias com hoje)');
reset role;
select pg_temp.ok((select count(*) = 2 and count(distinct lote) = 1 and count(valor) = 1 from mi_creditos where conta_id = '40000000-0000-0000-0000-0000000000c1'),
  'creditos: um lote, valor só no 1º registro');
set role authenticated;
select mi_creditos_adicionar('{"telas":["41000000-0000-0000-0000-0000000000c1"],"dias":30}');
select pg_temp.ok((select valida_ate = mi_hoje() + 59 from mi_telas where id = '41000000-0000-0000-0000-0000000000c1'), 'creditos: TV em dia continua do último dia pago');
select pg_temp.erro2('select mi_creditos_adicionar(''{"telas":["41000000-0000-0000-0000-0000000000c1"],"dias":-10}'')', 'motivo', 'creditos: tirar dias exige motivo');
select mi_creditos_adicionar('{"telas":["41000000-0000-0000-0000-0000000000c1"],"dias":-10,"obs":"lançado a mais"}');
select pg_temp.ok((select valida_ate = mi_hoje() + 49 from mi_telas where id = '41000000-0000-0000-0000-0000000000c1'), 'creditos: tira dias com motivo');
reset role;
set role service_role;
select pg_temp.ok(not mi_tela_pausada('41000000-0000-0000-0000-0000000000c1') and (mi_tv_liberacao('41000000-0000-0000-0000-0000000000c1') ->> 'liberada_ate')::date = mi_hoje() + 52,
  'creditos: com dias, passa; liberada até o último dia + tolerância');
reset role;
-- dias acabaram: tolerância e pausa
update mi_telas set valida_ate = mi_hoje() - 3 where id = '41000000-0000-0000-0000-0000000000c2';
set role service_role;
select pg_temp.ok(not mi_tela_pausada('41000000-0000-0000-0000-0000000000c2'), 'creditos: dentro da tolerância continua passando');
reset role;
update mi_telas set valida_ate = mi_hoje() - 4 where id = '41000000-0000-0000-0000-0000000000c2';
set role service_role;
select pg_temp.ok(mi_tela_pausada('41000000-0000-0000-0000-0000000000c2'), 'creditos: passou da tolerância, pausa sozinha');
reset role;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select mi_conta_tolerancia('40000000-0000-0000-0000-0000000000c1', 10);
reset role;
set role service_role;
select pg_temp.ok(not mi_tela_pausada('41000000-0000-0000-0000-0000000000c2'), 'creditos: tolerância maior do cliente libera de novo');
reset role;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select mi_conta_tolerancia('40000000-0000-0000-0000-0000000000c1', 0);
select mi_creditos_adicionar('{"telas":["41000000-0000-0000-0000-0000000000c2"],"dias":30}');
select pg_temp.ok((select valida_ate = mi_hoje() + 29 from mi_telas where id = '41000000-0000-0000-0000-0000000000c2'), 'creditos: TV pausada recebe os dias contando de hoje');
select pg_temp.erro2('select mi_tela_isenta(''41000000-0000-0000-0000-0000000000c2'', true, '''')', 'motivo', 'creditos: isentar exige motivo');
select mi_tela_isenta('41000000-0000-0000-0000-0000000000c3', true, 'TV de demonstração');
reset role;
update mi_telas set valida_ate = null where id = '41000000-0000-0000-0000-0000000000c3';
set role service_role;
select pg_temp.ok(not mi_tela_pausada('41000000-0000-0000-0000-0000000000c3') and mi_tv_liberacao('41000000-0000-0000-0000-0000000000c3') -> 'liberada_ate' = 'null'::jsonb,
  'creditos: TV isenta passa sem dias e sem limite');
reset role;
-- extrato: cliente vê sem valor e sem quem; Nervia vê tudo
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) >= 4 and count(valor) = 0 and bool_and(user_nome = 'Nervia') from mi_creditos_extrato('40000000-0000-0000-0000-0000000000c1')),
  'creditos: cliente vê o extrato da conta, sem valor');
select pg_temp.ok((select count(*) = 0 from mi_creditos_extrato('40000000-0000-0000-0000-000000000002')), 'creditos: cliente não vê o extrato de outra conta');
select pg_temp.ok((select valida_ate is not null from mi_telas where id = '41000000-0000-0000-0000-0000000000c1'), 'creditos: cliente lê a data dos dias da TV');
-- trocar aparelho: mantém os dias; o aparelho antigo perde o token
reset role;
set role service_role;
insert into mit select 'codc', mi_tv_codigo('aparelho-novo-c1', '1.2.3.9') ->> 'codigo';
reset role;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select mi_tela_trocar_aparelho('41000000-0000-0000-0000-0000000000c1', (select v from mit where k = 'codc'));
reset role;
select pg_temp.ok((select token_hash is null and aparelho = 'aparelho-novo-c1' and valida_ate = mi_hoje() + 49 from mi_telas where id = '41000000-0000-0000-0000-0000000000c1'),
  'creditos: trocar aparelho mantém os dias e derruba o token antigo');
set role service_role;
select pg_temp.ok((mi_tv_aguardar('aparelho-novo-c1', (select v from mit where k = 'codc')) ->> 'situacao') = 'vinculado', 'creditos: aparelho novo recebe o token da mesma TV');
reset role;
select pg_temp.erro2('update mi_creditos set dias = 999', 'não se altera', 'creditos: extrato somente inclusão');
select pg_temp.erro2('delete from mi_creditos', 'não se altera', 'creditos: extrato não se apaga');
select pg_temp.ok((select count(*) from auditoria where acao in ('midia_creditos_adicionados', 'midia_creditos_retirados', 'midia_tolerancia_alterada', 'midia_tv_isenta', 'midia_aparelho_trocado')) >= 7,
  'creditos: tudo auditado');
reset request.jwt.claim.sub;

-- ================================================================ Mídia Indoor: aviso de dias de uso por e-mail (2.6)
reset role;
insert into app_acessos (user_id, app_id) values ('00000000-0000-0000-0000-00000000000b', 'midia') on conflict do nothing;
update mi_contas set tolerancia_dias = 3 where id = '40000000-0000-0000-0000-0000000000c1';
update mi_telas set valida_ate = mi_hoje() + 6 where id = '41000000-0000-0000-0000-0000000000c1';   -- faltam 7
update mi_telas set valida_ate = mi_hoje() + 40 where id = '41000000-0000-0000-0000-0000000000c2';  -- longe
select pg_temp.ok(_mi_cred_etapa(mi_hoje() + 6, 3, mi_hoje()) = 7 and _mi_cred_etapa(mi_hoje() + 2, 3, mi_hoje()) = 3
  and _mi_cred_etapa(mi_hoje(), 3, mi_hoje()) = 1 and _mi_cred_etapa(mi_hoje() - 1, 3, mi_hoje()) = 0
  and _mi_cred_etapa(mi_hoje() - 4, 3, mi_hoje()) = -1 and _mi_cred_etapa(mi_hoje() - 12, 3, mi_hoje()) is null
  and _mi_cred_etapa(mi_hoje() + 7, 3, mi_hoje()) is null and _mi_cred_etapa(mi_hoje() - 1, 0, mi_hoje()) = -1,
  'avisos midia: etapas 7, 3, 1, acabou (tolerância), pausada e fim dos avisos');
set role service_role;
create temp table mav as select mi_avisos_pendentes() as j;
reset role;
select pg_temp.ok((select jsonb_array_length(j) = 1 and j->0->>'conta' = 'Créditos A'
   and jsonb_array_length(j->0->'telas') = 1 and (j->0->'telas'->0->>'etapa')::int = 7 and (j->0->'telas'->0->>'faltam')::int = 7
   and j->0->'emails' ? 'marco@nervia.com.br' and j->0->'emails' ? 'financeiro@linum.com.br' and not (j->0->'emails' ? 'outro@x.com') from mav),
  'avisos midia: TV com 7 dias entra, para a Nervia e para quem vê a conta com o app; TV com dias sobrando e isenta ficam fora');
set role service_role;
select mi_cred_aviso_marcar('41000000-0000-0000-0000-0000000000c1', mi_hoje() + 6, 7);
select pg_temp.ok(jsonb_array_length(mi_avisos_pendentes()) = 0, 'avisos midia: etapa já avisada não repete');
select pg_temp.ok((mi_avisos_pendentes(mi_hoje() + 4) -> 0 -> 'telas' -> 0 ->> 'etapa')::int = 3, 'avisos midia: 3 dias antes, nova etapa');
select pg_temp.ok((mi_avisos_pendentes(mi_hoje() + 8) -> 0 -> 'telas' -> 0 ->> 'etapa')::int = 0, 'avisos midia: acabou os dias (tolerância)');
select pg_temp.ok((mi_avisos_pendentes(mi_hoje() + 12) -> 0 -> 'telas' -> 0 ->> 'etapa')::int = -1, 'avisos midia: TV pausada');
select pg_temp.ok(jsonb_array_length(mi_avisos_pendentes(mi_hoje() + 30)) = 0 or (mi_avisos_pendentes(mi_hoje() + 30) -> 0 -> 'telas' -> 0 ->> 'tela') <> 'TV 1',
  'avisos midia: pausada há mais de uma semana para de avisar');
reset role;
update mi_telas set valida_ate = mi_hoje() + 4 where id = '41000000-0000-0000-0000-0000000000c1';   -- outra data: recomeça
set role service_role;
select pg_temp.ok((mi_avisos_pendentes() -> 0 -> 'telas' -> 0 ->> 'etapa')::int = 7, 'avisos midia: data nova (pôr dias) recomeça as etapas');
reset role;
update mi_contas set ativo = false where id = '40000000-0000-0000-0000-0000000000c1';
set role service_role;
select pg_temp.ok(jsonb_array_length(mi_avisos_pendentes()) = 0, 'avisos midia: conta inativa não avisa');
reset role;
update mi_contas set ativo = true where id = '40000000-0000-0000-0000-0000000000c1';
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2('select mi_avisos_pendentes()', 'permission', 'avisos midia: tela não lê os pendentes');
select pg_temp.erro2('select * from mi_cred_avisos', 'permission', 'avisos midia: tela não lê os avisos marcados');
select pg_temp.ok('financeiro@linum.com.br' = any (mi_avisos_destinos('40000000-0000-0000-0000-0000000000c1')), 'avisos midia: cliente vê quem recebe os avisos da conta dele');
select pg_temp.ok(cardinality(mi_avisos_destinos('40000000-0000-0000-0000-000000000002')) = 0, 'avisos midia: e não os de outra conta');
reset role;
reset request.jwt.claim.sub;

-- ================================================================ Mídia Indoor: atualização do app pelo painel (2.7)
reset role;
update mi_telas set versao_app = '1.10' where id = '41000000-0000-0000-0000-0000000000c1';
update mi_telas set versao_app = '1.11' where id = '41000000-0000-0000-0000-0000000000c2';
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2('select mi_tela_atualizar(array[''41000000-0000-0000-0000-0000000000c1''::uuid], ''{"codigo":12,"nome":"1.11","sha256":"' || repeat('a', 64) || '"}'')', 'equipe Nervia', 'atualizar app: cliente não pede');
select pg_temp.erro2('update mi_telas set atualizar = ''{}''', 'permission', 'atualizar app: tela não grava direto');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.erro2('select mi_tela_atualizar(array[''41000000-0000-0000-0000-0000000000c1''::uuid], ''{"codigo":12,"nome":"1.11","sha256":"x"}'')', 'inválida', 'atualizar app: versão inválida recusada');
select pg_temp.ok(mi_tela_atualizar(array['41000000-0000-0000-0000-0000000000c1'::uuid, '41000000-0000-0000-0000-0000000000c2'::uuid],
  ('{"codigo":12,"nome":"1.11","sha256":"' || repeat('a', 64) || '"}')::jsonb) = 1, 'atualizar app: pede só para a TV que não está na versão');
reset role;
select pg_temp.ok((select atualizar->>'nome' = '1.11' and (atualizar->>'codigo')::int = 12 and atualizar ? 'pedido_em' from mi_telas where id = '41000000-0000-0000-0000-0000000000c1')
  and (select atualizar is null from mi_telas where id = '41000000-0000-0000-0000-0000000000c2'), 'atualizar app: pedido gravado na TV');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select atualizar is not null from mi_telas where id = '41000000-0000-0000-0000-0000000000c1'), 'atualizar app: cliente vê que a atualização foi pedida');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select mi_tela_atualizar(array['41000000-0000-0000-0000-0000000000c1'::uuid], null);
reset role;
select pg_temp.ok((select atualizar is null from mi_telas where id = '41000000-0000-0000-0000-0000000000c1')
  and (select count(*) = 2 from auditoria where acao in ('midia_app_atualizacao_pedida', 'midia_app_atualizacao_cancelada')), 'atualizar app: cancelar e auditoria');
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- Buscador 1.10: carga de NFS-e (nf_nfse_atrasadas)
reset role;
reset request.jwt.claim.sub;
update nf_empresas set cert_secret_id = gen_random_uuid(), busca_automatica = true, ativo = true, cert_validade = now() + interval '1 year' where cnpj in ('77777777000177', '77777777000178');
insert into nf_log (cnpj, origem, mensagem) values
  ('77777777000177', 'NFSE', 'Baixado até o NSU 550; o restante continua na próxima busca. {}'),
  ('77777777000178', 'NFSE', 'Baixado até o NSU 90; o restante continua na próxima busca. {}'),
  ('77777777000178', 'NFSE', 'Sincronização concluída. {}');
select pg_temp.ok('77777777000177' = any(nf_nfse_atrasadas()) and not '77777777000178' = any(nf_nfse_atrasadas()),
  'carga NFS-e: só a empresa cuja última busca parou no meio');
do $$ begin
  set local role authenticated;
  perform nf_nfse_atrasadas();
  raise exception 'devia recusar';
exception when insufficient_privilege then null;
end $$;
select pg_temp.ok(true, 'carga NFS-e: tela não chama a lista');

-- ---------------------------------------------------------------- linum 2.58: promoções
reset role;
reset request.jwt.claim.sub;
insert into lin_estoque (variante_id, loja_id, quantidade) values ('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'gav'), 10)
  on conflict (variante_id, loja_id) do update set quantidade = excluded.quantidade;
create temp table lin_pr (k text primary key, v bigint); grant all on lin_pr to authenticated;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
select pg_temp.erro2($$select lin_promocao_salvar('{}')$$, 'Somente o Dono ou o Estoque', 'linum 2.58: vendedora não cria promoção');
select pg_temp.erro2($$insert into lin_promocoes (nome, inicio, fim) values ('x', current_date, current_date)$$, 'permission denied', 'linum 2.58: a tela não grava direto');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque
select pg_temp.erro2($$select lin_promocao_salvar(jsonb_build_object('nome', 'Semana', 'inicio', '2026-11-20', 'fim', '2026-11-10',
  'itens', jsonb_build_array(jsonb_build_object('produto_id', '10000000-0000-0000-0000-000000000001', 'preco', 400))))$$, 'não pode ser antes do início', 'linum 2.58: fim antes do início');
select pg_temp.erro2($$select lin_promocao_salvar(jsonb_build_object('nome', 'Semana', 'inicio', '2026-11-01', 'fim', '2026-11-30', 'itens', '[]'::jsonb))$$, 'pelo menos uma peça', 'linum 2.58: sem peça');
select pg_temp.erro2($$select lin_promocao_salvar(jsonb_build_object('nome', 'Semana', 'inicio', '2026-11-01', 'fim', '2026-11-30',
  'itens', jsonb_build_array(jsonb_build_object('produto_id', '10000000-0000-0000-0000-000000000001', 'preco', 489))))$$, 'menor que o preço de tabela', 'linum 2.58: preço da promoção tem de ser menor');
-- duas promoções válidas hoje para a peça: vale o menor preço
insert into lin_pr values ('a', lin_promocao_salvar(jsonb_build_object('nome', 'Semana do Linho', 'inicio', ((now() at time zone 'America/Sao_Paulo')::date - 1)::text,
  'fim', ((now() at time zone 'America/Sao_Paulo')::date + 5)::text, 'itens', jsonb_build_array(jsonb_build_object('produto_id', '10000000-0000-0000-0000-000000000001', 'preco', 400)))));
insert into lin_pr values ('b', lin_promocao_salvar(jsonb_build_object('nome', 'Queima Gávea', 'loja_id', (select v from lin_ids where k = 'gav'),
  'inicio', ((now() at time zone 'America/Sao_Paulo')::date)::text, 'fim', ((now() at time zone 'America/Sao_Paulo')::date)::text,
  'itens', jsonb_build_array(jsonb_build_object('produto_id', '10000000-0000-0000-0000-000000000001', 'variante_id', '20000000-0000-0000-0000-000000000002', 'preco', 350)))));
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora lê
select pg_temp.ok((select count(*) = 2 from lin_promocoes) and (select count(*) = 2 from lin_promo_itens), 'linum 2.58: a equipe vê as promoções (a venda precisa)');
insert into lin_vd values ('pr1', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'data', ((now() at time zone 'America/Sao_Paulo')::date)::text,
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 2, 'valor_unitario', 350, 'desconto_pct', 28.43)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 700))))::text);
insert into lin_vd values ('pr2', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'data', ((now() at time zone 'America/Sao_Paulo')::date)::text,
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 489)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 489))))::text);
reset role;
select pg_temp.ok((select promocao_nome = 'Queima Gávea' and promocao_id = (select v from lin_pr where k = 'b') from lin_venda_itens where venda_id = (select v from lin_vd where k = 'pr1')::bigint),
  'linum 2.58: peça vendida pelo menor preço válido fica marcada com essa promoção');
select pg_temp.ok((select promocao_id is null from lin_venda_itens where venda_id = (select v from lin_vd where k = 'pr2')::bigint),
  'linum 2.58: vendida pelo preço cheio não fica marcada');
select pg_temp.ok((select nome = 'Queima Gávea' and preco = 350 from _lin_promo_da('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'gav'), (now() at time zone 'America/Sao_Paulo')::date))
  and (select nome = 'Semana do Linho' and preco = 400 from _lin_promo_da('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'ipa'), (now() at time zone 'America/Sao_Paulo')::date))
  and not exists (select 1 from _lin_promo_da('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'gav'), '2026-01-01')),
  'linum 2.58: promoção só na loja e nas datas dela; a de todas as lojas vale em Ipanema');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2($$select lin_promocoes_resumo()$$, 'Somente o Dono ou o Estoque', 'linum 2.58: vendedora não vê o resultado');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok((select (lin_promocoes_resumo() -> (select v from lin_pr where k = 'b')::text ->> 'pecas')::int = 2
  and (lin_promocoes_resumo() -> (select v from lin_pr where k = 'b')::text ->> 'desconto')::numeric = 278), 'linum 2.58: resultado da promoção (peças e desconto dado)');
-- 2.64: peça pelo preço cheio + desconto geral que a deixa no preço da promoção = promoção marcada
insert into lin_vd values ('pr3', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'data', ((now() at time zone 'America/Sao_Paulo')::date)::text,
  'desconto', 139, 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 489)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 350))))::text);
insert into lin_vd values ('pr4', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'data', ((now() at time zone 'America/Sao_Paulo')::date)::text,
  'desconto', 50, 'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000002', 'quantidade', 1, 'valor_unitario', 489)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 439))))::text);
select pg_temp.ok((lin_promocoes_resumo() -> (select v from lin_pr where k = 'b')::text ->> 'pecas')::int = 3
  and (lin_promocoes_resumo() -> (select v from lin_pr where k = 'b')::text ->> 'desconto')::numeric = 417, 'linum 2.64: resultado da promoção conta o desconto geral');
-- 2.65: vendas da promoção (Dono e Estoque; o nome de quem vendeu só para o Dono)
select pg_temp.ok((select jsonb_array_length(d) = 2 and (d -> 1 ->> 'liquido')::numeric = 350 and (d -> 1 ->> 'desconto_geral')::boolean and d -> 0 ->> 'vendedora' is null
  from (select lin_promocao_vendas((select v from lin_pr where k = 'b')::bigint) d) x), 'linum 2.65: Estoque vê as peças vendidas na promoção, com o valor líquido, sem quem vendeu');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2(format($$select lin_promocao_vendas(%s)$$, (select v from lin_pr where k = 'b')), 'Somente o Dono ou o Estoque', 'linum 2.65: vendedora não vê as vendas da promoção');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select d -> 0 ->> 'vendedora' is not null from (select lin_promocao_vendas((select v from lin_pr where k = 'b')::bigint) d) x), 'linum 2.65: o Dono vê quem vendeu');
-- 2.81: peças em cor/tamanho desativado (só Dono e Estoque; saída pela lin_movimentar mesmo desativada)
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select lin_variante_ativar('20000000-0000-0000-0000-000000000002', false);
select lin_movimentar('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'gav')::uuid, 'entrada', 2, null, 'teste 2.81');
select pg_temp.ok((select bool_or(x ->> 'variante_id' = '20000000-0000-0000-0000-000000000002' and (x ->> 'quantidade')::int >= 2 and not (x ->> 'variante_ativa')::boolean)
  from jsonb_array_elements(lin_desativadas_estoque()) x), 'linum 2.81: cor/tamanho desativado com peça aparece na lista');
select pg_temp.ok((select not exists (select 1 from jsonb_array_elements(lin_estoque_ler() -> 'estoque') e where e ->> 0 = '20000000-0000-0000-0000-000000000002')),
  'linum 2.81: e não entra no estoque da tela');
select lin_movimentar('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'gav')::uuid, 'saida', 2, null, 'teste 2.81');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2($$select lin_desativadas_estoque()$$, 'Somente o Dono ou o Estoque', 'linum 2.81: vendedora não vê a lista');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select lin_variante_ativar('20000000-0000-0000-0000-000000000002', true);
-- linum 2.82: peça sem preço de venda não vende (venda, troca nova, malinha/reserva)
create temp table if not exists lin_sp (k text primary key, v text);
grant all on lin_sp to authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono
insert into lin_sp values ('p', lin_produto_salvar('{"referencia":"SP-282","descricao":"Colar sem preço","preco_venda":0}')::text);
select lin_variantes_criar((select v from lin_sp where k = 'p')::uuid, array['Metal'], array['Único']);
insert into lin_sp select 'v', id::text from lin_variantes where produto_id = (select v from lin_sp where k = 'p')::uuid;
select lin_movimentar((select v from lin_sp where k = 'v')::uuid, (select v from lin_ids where k = 'gav')::uuid, 'entrada', 3, null, 'teste 2.82');
select pg_temp.erro2(format($$select lin_venda_registrar('{"loja_id":"%s","itens":[{"variante_id":"%s","quantidade":1,"valor_unitario":50}],"pagamentos":[{"forma":"pix","valor":50}]}')$$,
  (select v from lin_ids where k = 'gav'), (select v from lin_sp where k = 'v')), 'sem preço de venda', 'linum 2.82: venda de peça sem preço é recusada (mesmo com valor digitado)');
select pg_temp.ok((select quantidade = 3 from lin_estoque where variante_id = (select v from lin_sp where k = 'v')::uuid and loja_id = (select v from lin_ids where k = 'gav')::uuid),
  'linum 2.82: e o estoque não muda');
select lin_produto_salvar(jsonb_build_object('id', (select v from lin_sp where k = 'p'), 'referencia', 'SP-282', 'descricao', 'Colar sem preço', 'preco_venda', 120));
select pg_temp.ok(lin_venda_registrar(format('{"loja_id":"%s","itens":[{"variante_id":"%s","quantidade":1}],"pagamentos":[{"forma":"pix","valor":120}]}',
  (select v from lin_ids where k = 'gav'), (select v from lin_sp where k = 'v'))::jsonb) > 0, 'linum 2.82: com o preço cadastrado vende');
-- linum 2.84: peça devolvida sai do Lucro da venda original; ranking sem o crédito da cliente
insert into lin_sp values ('va', lin_venda_registrar(format('{"loja_id":"%s","vendedora_id":"00000000-0000-0000-0000-00000000000c","cliente_id":"%s","itens":[{"variante_id":"%s","quantidade":1}],"pagamentos":[{"forma":"pix","valor":120}]}',
  (select v from lin_ids where k = 'gav'), (select v from lin_vd where k = 'cli'), (select v from lin_sp where k = 'v'))::jsonb)::text);
select pg_temp.ok((select count(*) = 1 and sum(vendido) = 120 from lin_lucro_itens(current_date - 60, current_date + 1) where venda_id = (select v from lin_sp where k = 'va')::bigint),
  'linum 2.84: venda entra no Lucro');
select lin_troca_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'venda_id', (select v from lin_sp where k = 'va')::bigint,
  'devolvidas', jsonb_build_array(jsonb_build_object('variante_id', (select v from lin_sp where k = 'v'), 'quantidade', 1)), 'devolucao_forma', 'credito_loja'));
select pg_temp.ok((select count(*) = 0 from lin_lucro_itens(current_date - 60, current_date + 1) where venda_id = (select v from lin_sp where k = 'va')::bigint),
  'linum 2.84: peça devolvida na troca sai do Lucro da venda original');
insert into lin_sp values ('vb', lin_venda_registrar(format('{"loja_id":"%s","vendedora_id":"00000000-0000-0000-0000-00000000000c","cliente_id":"%s","itens":[{"variante_id":"%s","quantidade":2}],"pagamentos":[{"forma":"credito_loja","valor":120},{"forma":"pix","valor":120}]}',
  (select v from lin_ids where k = 'gav'), (select v from lin_vd where k = 'cli'), (select v from lin_sp where k = 'v'))::jsonb)::text);
select pg_temp.ok((select sum(quantidade) = 2 and sum(vendido) = 240 from lin_lucro_itens(current_date - 60, current_date + 1) where venda_id = (select v from lin_sp where k = 'vb')::bigint)
  and (select credito_usado = 120 from lin_vendas where id = (select v from lin_sp where k = 'vb')::bigint),
  'linum 2.84: a venda nova com o crédito entra inteira no Lucro (R$ 240)');
select pg_temp.ok((select (p->>'valor')::numeric = (select sum(valor_total - credito_usado) from lin_vendas where vendedora_id = '00000000-0000-0000-0000-00000000000c'
      and cancelada_em is null and data between date_trunc('month', current_date)::date and (date_trunc('month', current_date) + interval '1 month - 1 day')::date)
    from jsonb_array_elements(lin_ranking(date_trunc('month', current_date)::date, (date_trunc('month', current_date) + interval '1 month - 1 day')::date)->'participantes') p
   where p->>'user_id' = '00000000-0000-0000-0000-00000000000c'),
  'linum 2.84: ranking soma o valor das vendas sem o crédito da cliente');
select pg_temp.ok((select count(*) = 1 and sum(quantidade) = 1 from lin_vendas_devolucoes(array[(select v from lin_sp where k = 'va')::bigint, (select v from lin_sp where k = 'vb')::bigint])),
  'linum 2.85: Dono vê a peça devolvida da venda (e nada na venda sem devolução)');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 1 from lin_vendas_devolucoes(array[(select v from lin_sp where k = 'va')::bigint])),
  'linum 2.85: quem vendeu vê a devolução, mesmo feita por outra pessoa');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok((select count(*) = 0 from lin_vendas_devolucoes(array[(select v from lin_sp where k = 'va')::bigint])),
  'linum 2.85: outra vendedora não vê');
-- linum 3.4: pré-venda (rascunho da venda, sem mexer no estoque; vender e descartar só quem fez ou o Dono)
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_movimentar((select v from lin_sp where k = 'v')::uuid, (select v from lin_ids where k = 'gav')::uuid, 'entrada', 5, null, 'teste 2.94');
insert into lin_sp select 'q0', quantidade::text from lin_estoque where variante_id = (select v from lin_sp where k = 'v')::uuid and loja_id = (select v from lin_ids where k = 'gav')::uuid;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2(format($$select lin_prevenda_salvar('{"loja_id":"%s","pendencia":"","dados":{"itens":[{"vid":"%s","q":"1"}]}}')$$,
  (select v from lin_ids where k = 'gav'), (select v from lin_sp where k = 'v')), 'o que precisa ser conferido', 'linum 3.4: pré-venda exige a pendência');
select pg_temp.erro2(format($$select lin_prevenda_salvar('{"loja_id":"%s","pendencia":"conferir","dados":{"itens":[]}}')$$,
  (select v from lin_ids where k = 'gav')), 'ao menos uma peça', 'linum 3.4: pré-venda sem peça é recusada');
insert into lin_sp values ('pv', lin_prevenda_salvar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'pendencia', 'preço da SP-282 errado', 'total', 240,
  'dados', jsonb_build_object('itens', jsonb_build_array(jsonb_build_object('vid', (select v from lin_sp where k = 'v'), 'q', '2', 'tab', 120)))))::text);
select pg_temp.ok((select situacao = 'aberta' and pecas = 2 and total = 240 and criado_por = '00000000-0000-0000-0000-00000000000c' from lin_prevendas where id = (select v from lin_sp where k = 'pv')::bigint)
,
  'linum 3.4: pré-venda salva');
select lin_prevenda_salvar(jsonb_build_object('id', (select v from lin_sp where k = 'pv'), 'loja_id', (select v from lin_ids where k = 'gav'), 'pendencia', 'peça está em Ipanema', 'total', 240,
  'dados', jsonb_build_object('itens', jsonb_build_array(jsonb_build_object('vid', (select v from lin_sp where k = 'v'), 'q', '2', 'tab', 120)))));
select pg_temp.ok((select pendencia = 'peça está em Ipanema' and atualizado_em is not null from lin_prevendas where id = (select v from lin_sp where k = 'pv')::bigint),
  'linum 3.4: quem fez atualiza a pré-venda');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
select pg_temp.ok((select count(*) from lin_prevendas where id = (select v from lin_sp where k = 'pv')::bigint) = (case when lin_controla_estoque() then 1 else 0 end),
  'linum 3.4: Estoque vê a pré-venda; outra vendedora não');
select pg_temp.erro2(format($$select lin_prevenda_descartar(%s, 'não quero')$$, (select v from lin_sp where k = 'pv')), 'Só quem fez a pré-venda', 'linum 3.4: outra pessoa não descarta a pré-venda');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 1 from lin_prevendas where id = (select v from lin_sp where k = 'pv')::bigint), 'linum 3.4: Dono vê a pré-venda');
select pg_temp.ok((select quantidade = (select v from lin_sp where k = 'q0')::int from lin_estoque where variante_id = (select v from lin_sp where k = 'v')::uuid and loja_id = (select v from lin_ids where k = 'gav')::uuid), 'linum 3.4: pré-venda não mexe no estoque');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
insert into lin_sp values ('pvv', lin_prevenda_vender((select v from lin_sp where k = 'pv')::bigint, format('{"loja_id":"%s","itens":[{"variante_id":"%s","quantidade":2}],"pagamentos":[{"forma":"pix","valor":240}]}',
  (select v from lin_ids where k = 'gav'), (select v from lin_sp where k = 'v'))::jsonb)::text);
select pg_temp.ok((select situacao = 'vendida' and venda_id = (select v from lin_sp where k = 'pvv')::bigint from lin_prevendas where id = (select v from lin_sp where k = 'pv')::bigint)

  and (select vendedora_id = '00000000-0000-0000-0000-00000000000c' from lin_vendas where id = (select v from lin_sp where k = 'pvv')::bigint),
  'linum 3.4: vender a pré-venda registra a venda, baixa o estoque e fecha a pré-venda');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select quantidade = (select v from lin_sp where k = 'q0')::int - 2 from lin_estoque where variante_id = (select v from lin_sp where k = 'v')::uuid and loja_id = (select v from lin_ids where k = 'gav')::uuid), 'linum 3.4: a venda da pré-venda baixou o estoque');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.erro2(format($$select lin_prevenda_vender(%s, '{}')$$, (select v from lin_sp where k = 'pv')), 'já foi vendida', 'linum 3.4: pré-venda vendida não vende de novo');
insert into lin_sp values ('pv2', lin_prevenda_salvar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'pendencia', 'falta transferir', 'total', 120000,
  'dados', jsonb_build_object('itens', jsonb_build_array(jsonb_build_object('vid', (select v from lin_sp where k = 'v'), 'q', '1000')))))::text);
select pg_temp.erro2(format($$select lin_prevenda_vender(%s, '{"loja_id":"%s","itens":[{"variante_id":"%s","quantidade":1000}],"pagamentos":[{"forma":"pix","valor":120000}]}')$$,
  (select v from lin_sp where k = 'pv2'), (select v from lin_ids where k = 'gav'), (select v from lin_sp where k = 'v')), 'estoque', 'linum 3.4: venda recusada (falta peça) não fecha a pré-venda');
select pg_temp.ok((select situacao = 'aberta' from lin_prevendas where id = (select v from lin_sp where k = 'pv2')::bigint), 'linum 3.4: e a pré-venda continua aberta');
select pg_temp.erro2(format($$select lin_prevenda_descartar(%s, '')$$, (select v from lin_sp where k = 'pv2')), 'motivo', 'linum 3.4: descartar exige o motivo');
select lin_prevenda_descartar((select v from lin_sp where k = 'pv2')::bigint, 'a cliente desistiu');
select pg_temp.ok((select situacao = 'descartada' and motivo = 'a cliente desistiu' from lin_prevendas where id = (select v from lin_sp where k = 'pv2')::bigint), 'linum 3.4: pré-venda descartada com o motivo');
select pg_temp.erro2($$delete from lin_prevendas$$, 'permission denied', 'linum 3.4: a tela não apaga nem grava direto');
reset role;
select pg_temp.erro2($$delete from lin_prevendas$$, 'não se apaga', 'linum 3.4: pré-venda não se apaga');
select pg_temp.ok((select count(*) = 5 and count(distinct acao) = 4 from auditoria where acao in ('linum_prevenda_salva', 'linum_prevenda_alterada', 'linum_prevenda_vendida', 'linum_prevenda_descartada')),
  'linum 3.4: salvar, alterar, vender e descartar vão para a auditoria');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select lin_produto_salvar(jsonb_build_object('id', (select v from lin_sp where k = 'p'), 'referencia', 'SP-282', 'descricao', 'Colar sem preço', 'preco_venda', 0));
reset role;
select pg_temp.erro2(format($$insert into lin_cond_itens (condicional_id, variante_id, quantidade, referencia, descricao, cor, tamanho, edicao, preco_venda) values (999999, '%s', 1, 'SP-282', 'Colar sem preço', 'Metal', 'Único', '', 0)$$,
  (select v from lin_sp where k = 'v')), 'sem preço de venda', 'linum 2.82: malinha/reserva com peça sem preço é recusada');
select pg_temp.erro2(format($$insert into lin_troca_itens (troca_id, tipo, variante_id, referencia, descricao, cor, tamanho, edicao, quantidade, valor_unitario, valor_total) values (999999, 'nova', '%s', 'SP-282', 'Colar sem preço', 'Metal', 'Único', '', 1, 0, 0)$$,
  (select v from lin_sp where k = 'v')), 'sem preço de venda', 'linum 2.82: peça nova da troca sem preço é recusada');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
reset role;
select pg_temp.ok((select promocao_nome = 'Queima Gávea' and promocao_desconto_geral and valor_unitario = 489 from lin_venda_itens where venda_id = (select v from lin_vd where k = 'pr3')::bigint)
  and (select not promocao_desconto_geral from lin_venda_itens where venda_id = (select v from lin_vd where k = 'pr1')::bigint),
  'linum 2.64: desconto geral que deixa a peça no preço da promoção marca a promoção (valores não mudam)');
select pg_temp.ok((select promocao_id is null from lin_venda_itens where venda_id = (select v from lin_vd where k = 'pr4')::bigint),
  'linum 2.64: desconto geral menor que o da promoção não marca');
select pg_temp.erro2(format($$update lin_venda_itens set valor_unitario = 1 where venda_id = %s$$, (select v from lin_vd where k = 'pr3')),
  'Os itens não podem ser alterados', 'linum 2.64: os itens continuam sem alteração');
select pg_temp.erro2(format($$update lin_venda_itens set promocao_nome = 'x' where venda_id = %s$$, (select v from lin_vd where k = 'pr4')),
  'Os itens não podem ser alterados', 'linum 2.64: a promoção só é marcada pelo sistema');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dono
select lin_venda_cancelar((select v from lin_vd where k = 'pr3')::bigint, 'venda de teste da 2.64');
select lin_venda_cancelar((select v from lin_vd where k = 'pr4')::bigint, 'venda de teste da 2.64');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
-- alterar e cancelar
select lin_promocao_salvar(jsonb_build_object('id', (select v from lin_pr where k = 'a'), 'nome', 'Semana do Linho', 'inicio', ((now() at time zone 'America/Sao_Paulo')::date - 1)::text,
  'fim', ((now() at time zone 'America/Sao_Paulo')::date + 2)::text, 'itens', jsonb_build_array(jsonb_build_object('produto_id', '10000000-0000-0000-0000-000000000001', 'preco', 380))));
select pg_temp.erro2(format($$select lin_promocao_cancelar(%s, 'x')$$, (select v from lin_pr where k = 'b')), 'motivo do cancelamento', 'linum 2.58: cancelar exige motivo');
select lin_promocao_cancelar((select v from lin_pr where k = 'b'), 'acabou o estoque da promoção');
reset role;
select pg_temp.ok((select preco = 380 from lin_promo_itens where promocao_id = (select v from lin_pr where k = 'a'))
  and (select nome = 'Semana do Linho' and preco = 380 from _lin_promo_da('20000000-0000-0000-0000-000000000002', (select v from lin_ids where k = 'gav'), (now() at time zone 'America/Sao_Paulo')::date))
  and (select count(*) = 4 from auditoria where acao in ('linum_promocao_criada', 'linum_promocao_alterada', 'linum_promocao_cancelada') and detalhes ->> 'nome' in ('Semana do Linho', 'Queima Gávea'))
  and exists (select 1 from auditoria where acao = 'linum_promocao_criada') and exists (select 1 from auditoria where acao = 'linum_promocao_cancelada'),
  'linum 2.58: alterar troca o preço; cancelada deixa de valer; auditoria');
reset request.jwt.claim.sub;

-- ---------------------------------------------------------------- linum 2.59: crédito da devolução = valor líquido (desconto geral repartido)
reset role;
reset request.jwt.claim.sub;
insert into lin_estoque (variante_id, loja_id, quantidade) values ('20000000-0000-0000-0000-000000000003', (select v from lin_ids where k = 'gav'), 10)
  on conflict (variante_id, loja_id) do update set quantidade = excluded.quantidade;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
insert into lin_vd values ('dg1', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'data', ((now() at time zone 'America/Sao_Paulo')::date)::text,
  'desconto', 100,
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 2, 'valor_unitario', 300)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 500))))::text);
select pg_temp.ok((lin_venda_trocavel((select v from lin_vd where k = 'dg1')::bigint) -> 'itens' -> 0 ->> 'valor_unitario')::numeric = 250
  and (lin_venda_trocavel((select v from lin_vd where k = 'dg1')::bigint) ->> 'desconto_geral')::numeric = 100,
  'linum 2.59: peça devolvida vale o líquido pago (desconto geral de R$ 100 repartido: 2 × R$ 300 → R$ 250 cada)');
insert into lin_vd values ('dg2', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'), 'data', ((now() at time zone 'America/Sao_Paulo')::date)::text,
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1, 'valor_unitario', 280, 'desconto_pct', 22)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 280))))::text);
select pg_temp.ok((lin_venda_trocavel((select v from lin_vd where k = 'dg2')::bigint) -> 'itens' -> 0 ->> 'valor_unitario')::numeric = 280,
  'linum 2.59: sem desconto geral, vale o preço cobrado na peça');
reset role;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- linum 2.61: regras de comissão por loja e período
reset role;
reset request.jwt.claim.sub;
insert into lin_estoque (variante_id, loja_id, quantidade) values ('20000000-0000-0000-0000-000000000003', (select v from lin_ids where k = 'gav'), 20),
  ('20000000-0000-0000-0000-000000000003', (select v from lin_ids where k = 'ipa'), 20)
  on conflict (variante_id, loja_id) do update set quantidade = excluded.quantidade;
create temp table cm (k text primary key, v text); grant all on cm to authenticated;
insert into cm values ('hoje', ((now() at time zone 'America/Sao_Paulo')::date)::text);
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque
select pg_temp.erro2($$select lin_comissao_salvar(jsonb_build_object('user_id', '00000000-0000-0000-0000-00000000000d', 'pct', 2,
  'lojas', jsonb_build_array((select v from lin_ids where k = 'gav')), 'inicio', '2000-01-01'))$$, 'Só a Dona', 'linum 2.61: Estoque não cadastra regra de comissão');
-- sem regra = sem comissão
insert into cm values ('s1', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1, 'valor_unitario', 200)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 200))))::text);
insert into cm values ('s2', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'ipa'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1, 'valor_unitario', 300)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 300))))::text);
reset role;
select pg_temp.ok((select comissao_pct = 0 and comissao_valor = 0 from lin_vendas where id = (select v from cm where k = 's1')::bigint),
  'linum 2.61: sem regra, a venda sai sem comissão');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';   -- Dona
select pg_temp.erro2($$select lin_comissao_salvar(jsonb_build_object('user_id', '00000000-0000-0000-0000-00000000000d', 'pct', 0,
  'lojas', jsonb_build_array((select v from lin_ids where k = 'gav')), 'inicio', '2000-01-01'))$$, 'maior que zero', 'linum 2.61: 0% recusado (sem comissão = sem regra)');
select pg_temp.erro2($$select lin_comissao_salvar(jsonb_build_object('user_id', '00000000-0000-0000-0000-00000000000d', 'pct', 2,
  'lojas', '[]'::jsonb, 'inicio', '2000-01-01'))$$, 'pelo menos uma loja', 'linum 2.61: regra sem loja recusada');
select pg_temp.erro2($$select lin_comissao_salvar(jsonb_build_object('user_id', '00000000-0000-0000-0000-00000000000d', 'pct', 2,
  'lojas', jsonb_build_array((select v from lin_ids where k = 'gav')), 'inicio', '2026-11-10', 'fim', '2026-11-01'))$$, 'antes do início', 'linum 2.61: fim antes do início recusado');
-- regra retroativa só na Gávea: recalcula a venda da Gávea, não a de Ipanema
insert into cm values ('r1', (lin_comissao_salvar(jsonb_build_object('user_id', '00000000-0000-0000-0000-00000000000d', 'pct', 2,
  'lojas', jsonb_build_array((select v from lin_ids where k = 'gav')), 'inicio', '2000-01-01', 'observacao', 'só Gávea'))) ->> 'id');
reset role;
select pg_temp.ok((select comissao_pct = 2 and comissao_valor = 4 from lin_vendas where id = (select v from cm where k = 's1')::bigint)
  and (select comissao_pct = 0 from lin_vendas where id = (select v from cm where k = 's2')::bigint),
  'linum 2.61: regra com início no passado recalcula as vendas daquela loja (Gávea 2% = R$ 4) e não as da outra loja');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2($$select lin_comissao_salvar(jsonb_build_object('user_id', '00000000-0000-0000-0000-00000000000d', 'pct', 3,
  'lojas', jsonb_build_array((select v from lin_ids where k = 'gav'), (select v from lin_ids where k = 'ipa')), 'inicio', (select v from cm where k = 'hoje')))$$,
  'Já existe regra', 'linum 2.61: duas regras na mesma loja e no mesmo dia recusadas');
-- Ipanema com outro %, de hoje em diante sem fim
select lin_comissao_salvar(jsonb_build_object('user_id', '00000000-0000-0000-0000-00000000000d', 'pct', 5,
  'lojas', jsonb_build_array((select v from lin_ids where k = 'ipa')), 'inicio', (select v from cm where k = 'hoje')));
reset role;
select pg_temp.ok((select comissao_pct = 5 and comissao_valor = 15 from lin_vendas where id = (select v from cm where k = 's2')::bigint),
  'linum 2.61: outra loja com outro % (Ipanema 5% = R$ 15)');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';
insert into cm values ('s3', lin_venda_registrar(jsonb_build_object('loja_id', (select v from lin_ids where k = 'gav'),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', '20000000-0000-0000-0000-000000000003', 'quantidade', 1, 'valor_unitario', 100)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 100))))::text);
select pg_temp.ok((select count(*) = 2 from jsonb_array_elements(lin_comissoes_ler() -> 'regras')) and jsonb_array_length(lin_comissoes_ler() -> 'pessoas') = 0,
  'linum 2.61: a pessoa vê as próprias regras e não a lista da equipe');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select pg_temp.ok((select count(*) = 0 from jsonb_array_elements(lin_comissoes_ler() -> 'regras') r where r ->> 'user_id' <> '00000000-0000-0000-0000-00000000000c')
  and (select count(*) = 0 from lin_comissoes where user_id <> '00000000-0000-0000-0000-00000000000c'),
  'linum 2.61: vendedora não vê as regras das outras');
reset role;
select pg_temp.ok((select comissao_pct = 2 and comissao_valor = 2 from lin_vendas where id = (select v from cm where k = 's3')::bigint),
  'linum 2.61: venda nova usa a regra da loja e da data');
-- editar: a regra da Gávea termina ontem → a venda de hoje volta a ficar sem comissão
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((lin_comissao_salvar(jsonb_build_object('id', (select v from cm where k = 'r1'), 'pct', 2,
  'lojas', jsonb_build_array((select v from lin_ids where k = 'gav')), 'inicio', '2000-01-01', 'fim', ((select v from cm where k = 'hoje')::date - 1)::text)) ->> 'recalculadas')::int = 2,
  'linum 2.61: encurtar o período recalcula as vendas que saíram dele');
reset role;
select pg_temp.ok((select comissao_pct = 0 and comissao_valor = 0 from lin_vendas where id = (select v from cm where k = 's1')::bigint),
  'linum 2.61: venda fora do período fica sem comissão');
-- excluir a regra de Ipanema (motivo obrigatório) → venda de Ipanema volta a 0
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.erro2($$select lin_comissao_excluir((select max(id) from lin_comissoes where user_id = '00000000-0000-0000-0000-00000000000d'), 'x')$$, 'motivo', 'linum 2.61: excluir exige motivo');
select lin_comissao_excluir((select max(id) from lin_comissoes where user_id = '00000000-0000-0000-0000-00000000000d'), 'cadastrada errado');
reset role;
select pg_temp.ok((select comissao_pct = 0 from lin_vendas where id = (select v from cm where k = 's2')::bigint),
  'linum 2.61: excluir a regra recalcula as vendas dela');
select pg_temp.ok((select count(*) = 3 from auditoria where acao = 'linum_comissao_regra_criada' and detalhes ->> 'pessoa' is not null)
  and (select count(*) = 1 from auditoria where acao = 'linum_comissao_regra_alterada' and jsonb_array_length(detalhes -> 'vendas_recalculadas') = 2)
  and (select count(*) = 1 from auditoria where acao = 'linum_comissao_regra_excluida' and detalhes ->> 'motivo' = 'cadastrada errado'),
  'linum 2.61: regras criadas, alteradas e excluídas na auditoria, com as vendas recalculadas');
select pg_temp.erro2($$update lin_vendas set comissao_pct = 9 where id = (select v from cm where k = 's1')::bigint$$, 'Não pode ser alterada',
  'linum 2.61: a comissão da venda só muda pelo recálculo das regras');
reset role;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- linum 2.62: aba Início — o que mais vende (só Dona e Estoque, só em peças)
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';   -- vendedora
select pg_temp.erro2($$select lin_mais_vendidos(30)$$, 'Só a Dona e o Estoque', 'linum 2.62: vendedora não vê o que mais vende');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';   -- Estoque (lê as vendas de todos só por esta função)
insert into cm values ('mv', lin_mais_vendidos(30)::text);
reset role;
select pg_temp.ok(((select v from cm where k = 'mv')::jsonb ->> 'pecas')::int = (select sum(i.quantidade) from lin_venda_itens i join lin_vendas v on v.id = i.venda_id
    where v.cancelada_em is null and v.data >= (now() at time zone 'America/Sao_Paulo')::date - 29)
  and jsonb_array_length((select v from cm where k = 'mv')::jsonb -> 'cores') >= 1 and not ((select v from cm where k = 'mv') ~ 'valor|vendedora'),
  'linum 2.62: Estoque vê as peças vendidas de todas as vendas, por cor e tamanho, sem valores nem quem vendeu');
select pg_temp.ok((select count(*) from (select jsonb_array_elements(lin_mais_vendidos(30) -> 'produtos')) x) <= 10, 'linum 2.62: até 10 peças no ranking');
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- NVSintonia (laboratório)
insert into auth.users (id, email) values ('51000000-0000-0000-0000-000000000001', 'ana@sin.test'), ('51000000-0000-0000-0000-000000000002', 'bia@sin.test'),
  ('51000000-0000-0000-0000-000000000003', 'caio@sin.test');
select pg_temp.ok(not exists (select 1 from information_schema.role_table_grants where grantee in ('anon','authenticated') and table_name like 'sin\_%'),
  'sintonia: tela não lê nem grava as tabelas (só pelas funções)');
set role anon;
reset request.jwt.claim.sub;
select pg_temp.erro2($$select sin_espelho('p')$$, 'permission denied', 'sintonia: sem login não abre espelho');
reset role;
set role authenticated;
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000001';
select pg_temp.erro2($$select sin_espelho('p')$$, 'perfil', 'sintonia: precisa criar o perfil antes');
select pg_temp.ok((sin_perfil() ->> 'existe')::boolean = false, 'sintonia: perfil ainda não existe');
select sin_perfil_salvar('Ana');
select pg_temp.ok((sin_perfil() ->> 'id_dia') ~ '^SN-[A-Z0-9]{4}$', 'sintonia: ID do dia no formato SN-XXXX');
select pg_temp.ok(jsonb_array_length(sin_espelho('r') -> 'circulos') = 4 and (sin_espelho('r') -> 'circulos' -> 0 ->> 'gestor')::boolean,
  'sintonia: 360° nasce com gestor, pares, liderados e clientes internos');
select sin_circulo_criar('p', 'Família');
select pg_temp.erro2($$select sin_circulo_criar('p', 'família')$$, 'Já existe', 'sintonia: círculo com nome repetido recusado');
create temp table sinc as select (sin_espelho('p') -> 'circulos' -> 0 ->> 'codigo') as fam,
  (select c ->> 'codigo' from jsonb_array_elements(sin_espelho('r') -> 'circulos') c where c ->> 'nome' = 'Gestor') as gest,
  (select c ->> 'codigo' from jsonb_array_elements(sin_espelho('r') -> 'circulos') c where c ->> 'nome' = 'Pares') as pares;
select pg_temp.erro2($$select sin_responder((select fam from sinc), 'aparelho-da-ana-123456', '{4,4,4,4,4}')$$, 'é seu', 'sintonia: dono não responde o próprio convite');
reset role;
grant select on sinc to anon, authenticated;
set role anon;
reset request.jwt.claim.sub;
select pg_temp.ok(sin_convite_ler((select fam from sinc)) ->> 'dono' = 'Ana' and sin_convite_ler((select fam from sinc)) ->> 'circulo' = 'Família',
  'sintonia: convite abre sem login com o nome de quem pediu');
select sin_responder((select fam from sinc), 'aparelho-0000000001', '{5,5,4,4,5}');
select pg_temp.erro2($$select sin_responder((select fam from sinc), 'aparelho-0000000001', '{1,1,1,1,1}')$$, 'já respondeu', 'sintonia: o mesmo aparelho não responde duas vezes');
select pg_temp.erro2($$select sin_responder((select fam from sinc), 'aparelho-0000000009', '{1,1,1,1}')$$, 'todos os itens', 'sintonia: faltando item recusado');
select pg_temp.erro2($$select sin_responder((select fam from sinc), 'aparelho-0000000009', '{1,1,1,1,6}')$$, 'todos os itens', 'sintonia: nota acima de 5 recusada');
select sin_responder((select fam from sinc), 'aparelho-000000000' || i, '{3,4,3,4,3}') from generate_series(2, 4) i;
reset role;
select pg_temp.ok(not exists (select 1 from information_schema.columns where table_name = 'sin_respostas' and column_name in ('user_id','autor','criado_em','em','marca')),
  'sintonia: a resposta não guarda autor nem hora');
select pg_temp.ok((select count(*) = 4 and bool_and(not liberada) from sin_respostas), 'sintonia: 4 respostas esperando o lote, nenhuma liberada');
set role authenticated;
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000001';
select pg_temp.ok((sin_espelho('p') -> 'circulos' -> 0 ->> 'liberadas')::int = 0 and sin_espelho('p') -> 'circulos' -> 0 -> 'medias' = 'null'::jsonb,
  'sintonia: com 4 respostas o dono não vê nada nem a contagem');
reset role;
set role anon;
reset request.jwt.claim.sub;
select sin_responder((select fam from sinc), 'aparelho-0000000005', '{2,2,2,2,2}');
reset role;
set role authenticated;
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000001';
select pg_temp.ok((sin_espelho('p') -> 'circulos' -> 0 ->> 'liberadas')::int = 5 and sin_espelho('p') -> 'circulos' -> 0 -> 'medias' = 'null'::jsonb,
  'sintonia: lote fechado, mas sem autoavaliação o resultado fica escondido');
select pg_temp.erro2($$select sin_auto_salvar('p', '{4,4,4}')$$, 'todos os itens', 'sintonia: autoavaliação incompleta recusada');
select sin_auto_salvar('p', '{4,5,5,4,4}');
select pg_temp.ok((sin_espelho('p') -> 'circulos' -> 0 -> 'medias' ->> 0)::numeric = 3.2, 'sintonia: depois da autoavaliação aparece a média do círculo (3,2)');
select pg_temp.erro2($$select sin_auto_salvar('p', '{1,1,1,1,1}')$$, 'nova rodada', 'sintonia: autoavaliação não se refaz na mesma rodada');
select pg_temp.erro2($$select sin_nova_rodada('p')$$, '90 dias', 'sintonia: nova rodada só depois de 90 dias quando já há respostas');
select sin_nova_rodada('r');
select pg_temp.ok((sin_espelho('r') ->> 'rodada')::int = 2, 'sintonia: rodada sem respostas pode recomeçar na hora');
-- 360° (1.3, 5 competências de 0 a 5): gestor aparece com 1 resposta; pares com 3; "não tenho condições de avaliar" não conta
reset role;
set role anon;
reset request.jwt.claim.sub;
select pg_temp.erro2($$select sin_responder((select gest from sinc), 'aparelho-g0000000001', '{1,2,3,4}')$$, 'todos os itens', 'sintonia: 360° exige as 5 competências');
select pg_temp.erro2($$select sin_responder((select gest from sinc), 'aparelho-g0000000001', '{1,2,3,4,5,null,null,3,4,5}')$$, 'todos os itens', 'sintonia: 360° antigo de 10 itens recusado');
select pg_temp.erro2($$select sin_responder((select gest from sinc), 'aparelho-g0000000001', '{0,2,3,4,6}')$$, 'todos os itens', 'sintonia: 360° vai de 0 a 5');
select pg_temp.erro2($$select sin_responder((select gest from sinc), 'aparelho-g0000000001', '{null,null,null,null,null}')$$, 'todos os itens', 'sintonia: 360° precisa de ao menos uma nota');
select sin_responder((select gest from sinc), 'aparelho-g0000000001', '{5,4,0,4,null}');
select sin_responder((select pares from sinc), 'aparelho-p000000000' || i, ('{3,3,3,' || case when i = 1 then 'null' else '5' end || ',3}')::smallint[]) from generate_series(1, 3) i;
reset role;
set role authenticated;
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000001';
select sin_auto_salvar('r', '{5,5,5,5,5}');
select pg_temp.ok((select (c -> 'medias' ->> 0)::numeric = 5 and (c -> 'medias' ->> 2)::numeric = 0 and c -> 'medias' -> 4 = 'null'::jsonb and jsonb_array_length(c -> 'medias') = 5 from jsonb_array_elements(sin_espelho('r') -> 'circulos') c where c ->> 'nome' = 'Gestor'),
  'sintonia: gestor aparece com 1 resposta; nota 0 conta e "não tenho condições" fica vazio');
select pg_temp.ok((select (c -> 'medias' ->> 3)::numeric = 5 and (c ->> 'liberadas')::int = 3 from jsonb_array_elements(sin_espelho('r') -> 'circulos') c where c ->> 'nome' = 'Pares'),
  'sintonia: pares aparecem com 3 respostas; "não tenho condições" fica fora da média');
-- encontros por QR
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000002';
select sin_perfil_salvar('Bia');
create temp table sinq (cod text);
reset role; grant all on sinq to authenticated; set role authenticated;
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000001';
insert into sinq select sin_qr_gerar() ->> 'codigo';
select pg_temp.erro2($$select sin_qr_usar((select cod from sinq))$$, 'próprio', 'sintonia: não lê o próprio QR');
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000002';
select pg_temp.ok(sin_qr_usar((select lower(cod) from sinq)) ->> 'nome' = 'Ana', 'sintonia: Bia lê o QR da Ana e o encontro é registrado');
select pg_temp.erro2($$select sin_qr_usar((select cod from sinq))$$, 'inválido', 'sintonia: código do QR vale uma vez');
select pg_temp.ok(jsonb_array_length(sin_fichas()) = 1 and sin_fichas() -> 0 ->> 'nome' = 'Ana', 'sintonia: Bia tem uma ficha para avaliar a Ana');
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000001';
select pg_temp.ok(sin_fichas() -> 0 ->> 'nome' = 'Bia', 'sintonia: e a Ana uma para avaliar a Bia');
truncate sinq; insert into sinq select sin_qr_gerar() ->> 'codigo';
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000002';
select pg_temp.ok((sin_qr_usar((select cod from sinq)) ->> 'ok')::boolean = false, 'sintonia: a mesma dupla só se avalia uma vez a cada 30 dias');
select sin_avaliar((sin_fichas() -> 0 ->> 'id')::bigint, '{5,5,5,5,5}');
select pg_temp.ok(jsonb_array_length(sin_fichas()) = 0, 'sintonia: ficha some depois de usada');
reset role;
select pg_temp.ok((select count(*) = 1 from sin_enc_notas) and not exists (select 1 from information_schema.columns where table_name = 'sin_enc_notas' and column_name in ('avaliador','ficha_id','em')),
  'sintonia: nota do encontro guardada sem quem avaliou');
set role authenticated;
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000001';
select pg_temp.ok(sin_minha_nota() -> 'geral' = 'null'::jsonb and (sin_minha_nota() ->> 'n')::int = 0, 'sintonia: uma nota sozinha não aparece (lote de 5)');
reset role;
insert into sin_enc_notas (alvo, notas) select '51000000-0000-0000-0000-000000000001', '{4,4,4,4,4}' from generate_series(1, 3);
insert into sin_fichas (avaliador, alvo) values ('51000000-0000-0000-0000-000000000002', '51000000-0000-0000-0000-000000000001');
set role authenticated;
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000002';
select sin_avaliar((sin_fichas() -> 0 ->> 'id')::bigint, '{3,3,3,3,3}');
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000001';
select pg_temp.ok((sin_minha_nota() ->> 'n')::int = 5 and (sin_minha_nota() ->> 'geral')::numeric = round((10 * 3.5 + 20)::numeric / 15, 2),
  'sintonia: lote de 5 fechado; média com peso da dúvida ((10×3,5 + 20) ÷ 15)');
-- mapa
select pg_temp.erro2($$select sin_mapa(-22.98, -43.2, 300)$$, 'Visível no mapa', 'sintonia: só vê o mapa quem está visível');
select sin_mapa_visivel(true);
select sin_mapa(-22.98321, -43.20111, 300);
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000002';
select sin_mapa_visivel(true);
create temp table sinm as select sin_mapa(-22.98410, -43.20240, 500) as m;
reset role;
select pg_temp.ok((select jsonb_array_length(m -> 'pessoas') = 1 and (m -> 'pessoas' -> 0 -> 'nota' ->> 'n')::int = 5 and not (m::text ~ 'Ana|51000000') from sinm),
  'sintonia: no mapa aparece o ID do dia e a nota, nunca o nome');
select pg_temp.ok((select lat = -22.983 and lon = -43.201 from sin_posicoes where user_id = '51000000-0000-0000-0000-000000000001'), 'sintonia: guarda só a quadra (3 casas)');
set role authenticated;
set request.jwt.claim.sub = '51000000-0000-0000-0000-000000000001';
select sin_mapa_visivel(false);
reset role;
select pg_temp.ok(not exists (select 1 from sin_posicoes where user_id = '51000000-0000-0000-0000-000000000001'), 'sintonia: desligar o mapa apaga a posição');
-- excluir tudo
set role authenticated;
select sin_excluir_tudo();
reset role;
select pg_temp.ok(not exists (select 1 from sin_espelhos where dono = '51000000-0000-0000-0000-000000000001') and not exists (select 1 from sin_enc_notas where alvo = '51000000-0000-0000-0000-000000000001')
  and exists (select 1 from auth.users where id = '51000000-0000-0000-0000-000000000001'), 'sintonia: excluir apaga os dados do NVSintonia e mantém o login');
select pg_temp.ok((select count(*) >= 3 from auditoria where acao like 'sintonia_%') and not exists (select 1 from auditoria where acao like 'sintonia_%' and detalhes::text ~ 'notas'),
  'sintonia: ações na auditoria, sem nenhuma nota');
set role service_role;
select pg_temp.ok(sin_conta_limite('1.2.3.4') and sin_usuario_existe('BIA@sin.test') and not sin_usuario_existe('ninguem@sin.test'), 'sintonia: limite de contas e procura do e-mail (service role)');
reset role;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- NVSintonia 1.1: conta por chave, sem e-mail
set role authenticated;
select pg_temp.erro2($$select sin_chave_nova()$$, 'permission denied', 'sintonia 1.1: a tela não gera chave (só a função, service role)');
reset role;
set role anon;
select pg_temp.erro2($$select sin_chave_email('ABCD-EFGH-JKMN')$$, 'permission denied', 'sintonia 1.1: sem login não descobre o e-mail da chave direto no banco');
reset role;
set role service_role;
create temp table sink as select sin_chave_nova() as a, sin_chave_nova() as b;
reset role;
select pg_temp.ok((select (a ->> 'chave') ~ '^[2-9A-HJ-NP-Z]{4}-[2-9A-HJ-NP-Z]{4}-[2-9A-HJ-NP-Z]{4}$' and (a ->> 'email') ~ '^s-[0-9a-f]{40}@sintonia\.nervia\.com\.br$'
  and a ->> 'chave' <> b ->> 'chave' and a ->> 'email' <> b ->> 'email' from sink), 'sintonia 1.1: chave XXXX-XXXX-XXXX sem letras confusas e e-mail derivado, cada uma diferente');
set role service_role;
select pg_temp.ok((select sin_chave_email(lower(replace(a ->> 'chave', '-', ' '))) = a ->> 'email' from sink), 'sintonia 1.1: a chave digitada com minúsculas e espaços leva ao mesmo login');
select pg_temp.ok(sin_chave_email('ABCD-EFGH-IJKL') is null and sin_chave_email('123') is null, 'sintonia 1.1: chave com letra fora do alfabeto ou curta é inválida');
reset role;
select pg_temp.ok((select count(*) = 2 from sin_chaves) and not exists (select 1 from sin_chaves k, sink where k.hash ilike '%' || replace(sink.a ->> 'chave', '-', '') || '%'),
  'sintonia 1.1: o banco guarda só o resumo da chave, nunca a chave');
select pg_temp.erro2($$insert into sin_chaves (hash) select hash from sin_chaves limit 1$$, 'duplicate', 'sintonia 1.1: a mesma chave nunca existe duas vezes');
set role service_role;
select pg_temp.ok((select count(*) filter (where sin_entrar_limite('9.9.9.9')) = 20 from generate_series(1, 22)), 'sintonia 1.1: até 20 tentativas de entrar por hora por IP');
reset role;
insert into auth.users (id, email, raw_user_meta_data) values ('51000000-0000-0000-0000-000000000009', 'velho@sin.test', '{"nome":"Velho"}');
set role service_role;
select sin_perfil_email('51000000-0000-0000-0000-000000000009', 's-abc@sintonia.nervia.com.br');
select sin_conta_auditar('51000000-0000-0000-0000-000000000009', 'sintonia_email_trocado_por_chave');
reset role;
select pg_temp.ok((select email = 's-abc@sintonia.nervia.com.br' from perfis where user_id = '51000000-0000-0000-0000-000000000009')
  and exists (select 1 from auditoria where acao = 'sintonia_email_trocado_por_chave' and user_id = '51000000-0000-0000-0000-000000000009' and email is null),
  'sintonia 1.1: trocar o e-mail pela chave apaga o e-mail do perfil e fica na auditoria (sem e-mail nem chave)');
-- ---------------------------------------------------------------- NVSintonia 1.1: você na multidão
insert into auth.users (id, email) select ('52000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid, 'm' || i || '@sin.test' from generate_series(1, 12) i;
insert into sin_pessoas (user_id, nome) select ('52000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid, 'M' || i from generate_series(1, 12) i;
-- 9 pessoas com 5 notas liberadas (notas i/2 arredondadas) → ainda abaixo de 10
insert into sin_enc_notas (alvo, notas, liberada) select ('52000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid, array_fill(least(5, i / 2)::smallint, array[5]), true
  from generate_series(1, 9) i, generate_series(1, 5);
set role authenticated;
set request.jwt.claim.sub = '52000000-0000-0000-0000-000000000009';
select pg_temp.ok((sin_multidao() ->> 'com_nota')::int = 9 and sin_multidao() -> 'percentil' is null, 'sintonia 1.1: com menos de 10 pessoas com nota, só a contagem');
reset role;
insert into sin_enc_notas (alvo, notas, liberada) select ('52000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid, array_fill(5::smallint, array[5]), true
  from generate_series(10, 11) i, generate_series(1, 5);
set role authenticated;
create temp table sinmu as select sin_multidao() m;
reset role;
select pg_temp.ok((select (m ->> 'com_nota')::int = 11 and (m ->> 'percentil') is not null and jsonb_array_length(m -> 'faixas') = 10 and jsonb_array_length(m -> 'itens') = 5
  and (select sum(x::int) from jsonb_array_elements_text(m -> 'faixas') x) = 11 and not (m::text ~ 'M[0-9]|52000000|SN-') from sinmu),
  'sintonia 1.1: com 10 ou mais, percentil, itens e faixas, sem nome nem código de ninguém');
select pg_temp.ok((select (m ->> 'percentil')::int = round(100.0 * (select count(*) from generate_series(1, 11) i where i <> 9 and least(10, i / 2 * 2) / 2.0 * 0 + (select (public._sin_nota(('52000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid) ->> 'geral')::numeric) < (m ->> 'eu')::numeric) / 10) from sinmu),
  'sintonia 1.1: percentil = outras pessoas com nota menor ÷ outras pessoas com nota');
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- NVSintonia 1.2: perguntas novas + "não tenho condições de avaliar"
select pg_temp.ok(exists (select 1 from auditoria where acao = 'sintonia_avaliacoes_zeradas'), 'sintonia 1.2: a troca das perguntas zera as avaliações e fica na auditoria');
select pg_temp.ok(public._sin_notas_ok('p', '{5,null,4,null,3}') and not public._sin_notas_ok('p', '{null,null,null,null,null}')
  and not public._sin_notas_ok('p', '{5,null,4,null}'), 'sintonia 1.2: item vazio = não tenho condições de avaliar; ao menos uma nota; os 5 itens');
insert into auth.users (id, email) values ('53000000-0000-0000-0000-000000000001', 'z@sin.test');
insert into sin_pessoas (user_id, nome) values ('53000000-0000-0000-0000-000000000001', 'Z');
insert into sin_enc_notas (alvo, notas, liberada) select '53000000-0000-0000-0000-000000000001', case when g = 1 then '{5,2,5,5,5}' else '{5,null,5,5,5}' end::smallint[], true from generate_series(1, 5) g;
select pg_temp.ok((select (public._sin_nota('53000000-0000-0000-0000-000000000001') -> 'itens' ->> 1)::numeric
      = round((10 * (select case when count(notas[2]) >= 20 then avg(notas[2]) else 3.5 end from sin_enc_notas where liberada) + 2) / 11.0, 2)
  and (public._sin_nota('53000000-0000-0000-0000-000000000001') -> 'itens' ->> 0)::numeric
      = round((10 * (select case when count(notas[1]) >= 20 then avg(notas[1]) else 3.5 end from sin_enc_notas where liberada) + 25) / 15.0, 2)),
  'sintonia 1.2: em cada item só quem avaliou entra na média (o vazio não vira zero)');
-- ---------------------------------------------------------------- NVAura 1.0: cartão com QR e nota da interação
insert into auth.users (id, email) values ('54000000-0000-0000-0000-000000000001', 'a@aura.test'), ('54000000-0000-0000-0000-000000000002', 'b@aura.test');
set role anon;
reset request.jwt.claim.sub;
select pg_temp.erro2($$select aur_cartao_salvar('Ana')$$, 'permission denied', 'aura: sem login não cria cartão');
select pg_temp.erro2($$select * from aur_cartoes$$, 'permission denied', 'aura: tela não lê as tabelas');
reset role;
set role authenticated;
set request.jwt.claim.sub = '54000000-0000-0000-0000-000000000001';
select pg_temp.ok((aur_meu_cartao() ->> 'existe')::boolean = false, 'aura: cartão ainda não existe');
select pg_temp.erro2($$select aur_cartao_salvar('Ana', 'http://x.com/foto.jpg')$$, 'Foto inválida', 'aura: foto só como imagem pequena embutida');
select pg_temp.erro2($$select aur_cartao_salvar('Ana', 'data:image/webp;base64,' || repeat('A', 90000))$$, 'Foto inválida', 'aura: foto grande demais recusada');
select pg_temp.erro2($$select aur_cartao_salvar('  ')$$, 'nome', 'aura: nome obrigatório');
select aur_cartao_salvar('Ana', 'data:image/webp;base64,AAAA');
create temp table aurc as select aur_meu_cartao() ->> 'codigo' as cod;
grant select on aurc to anon, authenticated;
select pg_temp.ok((select cod ~ '^[2-9A-HJ-NP-Z]{10}$' from aurc) and aur_meu_cartao() ->> 'foto' = 'data:image/webp;base64,AAAA'
  and (aur_meu_cartao() -> 'nota' ->> 'n')::int = 0 and aur_meu_cartao() ->> 'id_dia' ~ '^AU-',
  'aura: cartão criado com código do QR, foto e código do dia');
select aur_cartao_salvar('Ana Maria');
select pg_temp.ok(aur_meu_cartao() ->> 'foto' = 'data:image/webp;base64,AAAA' and aur_meu_cartao() ->> 'nome' = 'Ana Maria', 'aura: mudar o nome mantém a foto');
select pg_temp.erro2($$select aur_avaliar((select cod from aurc), 'aparelho-da-ana-0001', 5)$$, 'seu cartão', 'aura: ninguém avalia o próprio cartão');
reset role;
select pg_temp.ok(exists (select 1 from auditoria where acao = 'aura_cartao_criado' and user_id = '54000000-0000-0000-0000-000000000001'), 'aura: criação do cartão na auditoria');
set role anon;
reset request.jwt.claim.sub;
select pg_temp.ok(aur_cartao_ler((select cod from aurc)) ->> 'nome' = 'Ana Maria' and aur_cartao_ler(lower((select cod from aurc))) is not null
  and aur_cartao_ler('NAOEXISTE2') is null, 'aura: o QR abre o cartão sem login (aceita minúsculas); código errado não abre');
select aur_avaliar((select cod from aurc), 'aparelho-000000000001', 5);
select pg_temp.erro2($$select aur_avaliar((select cod from aurc), 'aparelho-000000000001', 4)$$, 'já avaliou este cartão hoje', 'aura: o mesmo aparelho avalia o mesmo cartão 1 vez por dia');
select pg_temp.erro2($$select aur_avaliar((select cod from aurc), 'aparelho-000000000009', 6)$$, '1 a 5', 'aura: nota de 1 a 5');
select pg_temp.erro2($$select aur_avaliar((select cod from aurc), 'aparelho-000000000009', 0)$$, '1 a 5', 'aura: zero não vale');
select pg_temp.erro2($$select aur_avaliar((select cod from aurc), 'curta', 3)$$, 'Aparelho', 'aura: marca do aparelho obrigatória');
select aur_avaliar((select cod from aurc), 'aparelho-00000000000' || i, n) from (values (2, 4), (3, 3), (4, 5)) v(i, n);
reset role;
select pg_temp.ok(not exists (select 1 from information_schema.columns where table_name = 'aur_notas' and column_name in ('user_id','autor','criado_em','em','marca','ip')),
  'aura: a nota não guarda autor, hora nem aparelho');
select pg_temp.ok((select count(*) = 4 and bool_and(not liberada) from aur_notas) and (select count(*) from aur_avaliados) = 4
  and not exists (select 1 from aur_avaliados where chave ~ 'aparelho'), 'aura: 4 notas esperando o lote; "já avaliou" só em hash');
set role anon;
select pg_temp.ok((aur_cartao_ler((select cod from aurc)) -> 'nota' ->> 'n')::int = 0, 'aura: com 4 notas o cartão ainda não muda');
select aur_avaliar((select cod from aurc), 'aparelho-000000000005', 4);
select pg_temp.ok((aur_cartao_ler((select cod from aurc)) -> 'nota' ->> 'n')::int = 5 and (aur_cartao_ler((select cod from aurc)) -> 'nota' ->> 'media')::numeric = 4.2,
  'aura: na 5ª nota o lote fecha: 5 avaliações, média 4,2');
select aur_avaliar((select cod from aurc), 'aparelho-000000000006', 1);
select pg_temp.ok((aur_cartao_ler((select cod from aurc)) -> 'nota' ->> 'n')::int = 5, 'aura: a 6ª fica esperando o próximo lote');
reset role;
delete from aur_avaliados where true;   -- virada do dia: a chave do "já avaliou" leva a data, então no dia seguinte é outra
set role anon;
select aur_avaliar((select cod from aurc), 'aparelho-000000000001', 5);
select pg_temp.ok(true, 'aura: no dia seguinte o mesmo aparelho avalia de novo');
reset role;
-- QR novo invalida o antigo
set role authenticated;
set request.jwt.claim.sub = '54000000-0000-0000-0000-000000000001';
select aur_trocar_codigo();
select pg_temp.ok(aur_cartao_ler((select cod from aurc)) is null and aur_meu_cartao() ->> 'codigo' <> (select cod from aurc), 'aura: trocar o QR invalida o antigo (cartão impresso)');
-- mapa: quem vê aparece; só código do dia e nota
select pg_temp.erro2($$select aur_mapa(-22.9, -43.2, 500)$$, 'Aparecer no mapa', 'aura: para ver o mapa é preciso aparecer');
select aur_mapa_visivel(true);
select aur_mapa(-22.90123, -43.20123, 500);
set request.jwt.claim.sub = '54000000-0000-0000-0000-000000000002';
select aur_cartao_salvar('Bia');
select aur_mapa_visivel(true);
create temp table aurm as select aur_mapa(-22.9015, -43.2010, 1000) m;
reset role;
select pg_temp.ok((select jsonb_array_length(m -> 'pessoas') = 1 and m -> 'pessoas' -> 0 ->> 'id' ~ '^AU-' and (m -> 'pessoas' -> 0 -> 'nota' ->> 'n')::int = 5
  and not (m::text ~ 'Ana|foto|data:image|5400') from aurm), 'aura: no mapa só o código do dia e a nota, sem nome nem foto');
select pg_temp.ok((select lat = -22.901 and lon = -43.201 from aur_posicoes where user_id = '54000000-0000-0000-0000-000000000001'), 'aura: grava só a quadra (3 casas)');
set role authenticated;
set request.jwt.claim.sub = '54000000-0000-0000-0000-000000000001';
select aur_mapa_visivel(false);
reset role;
select pg_temp.ok(not exists (select 1 from aur_posicoes where user_id = '54000000-0000-0000-0000-000000000001'), 'aura: sair do mapa apaga a posição');
set role authenticated;
select aur_excluir_tudo();
reset role;
select pg_temp.ok(not exists (select 1 from aur_cartoes where user_id = '54000000-0000-0000-0000-000000000001')
  and not exists (select 1 from aur_notas where alvo = '54000000-0000-0000-0000-000000000001')
  and exists (select 1 from auth.users where id = '54000000-0000-0000-0000-000000000001'), 'aura: apagar tira cartão e notas e mantém o login');
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- NVAura 1.4: gerar uma chave nova
select sin_conta_auditar('54000000-0000-0000-0000-000000000002', 'aura_chave_trocada');
select pg_temp.ok(exists (select 1 from auditoria where acao = 'aura_chave_trocada' and user_id = '54000000-0000-0000-0000-000000000002'),
  'aura 1.4: troca de chave vai para a auditoria');
select pg_temp.erro2($$select sin_conta_auditar('54000000-0000-0000-0000-000000000002', 'qualquer_coisa')$$, 'Ação inválida', 'aura 1.4: auditoria da conta só aceita as ações conhecidas');
-- ---------------------------------------------------------------- NVAura 1.6: pedidos (leituras do QR) e total de avaliações
insert into auth.users (id, email) values ('54000000-0000-0000-0000-000000000003', 'c@aura.test');
set role authenticated;
set request.jwt.claim.sub = '54000000-0000-0000-0000-000000000003';
select aur_cartao_salvar('Caio');
create temp table aurc6 as select aur_meu_cartao() ->> 'codigo' as cod;
grant select on aurc6 to anon, authenticated;
select aur_cartao_ler((select cod from aurc6), 'aparelho-do-proprio-dono');
reset role;
set role anon;
reset request.jwt.claim.sub;
select aur_cartao_ler((select cod from aurc6), 'aparelho-leitor-00001');
select aur_cartao_ler((select cod from aurc6), 'aparelho-leitor-00001');
select aur_cartao_ler((select cod from aurc6), 'aparelho-leitor-00002');
select aur_cartao_ler((select cod from aurc6));
select aur_avaliar((select cod from aurc6), 'aparelho-leitor-00001', 5);
select pg_temp.ok((aur_cartao_ler((select cod from aurc6)) -> 'nota' ->> 'total')::int = 1 and (aur_cartao_ler((select cod from aurc6)) -> 'nota' ->> 'n')::int = 0
  and aur_cartao_ler((select cod from aurc6)) -> 'nota' -> 'media' = 'null'::jsonb and not (aur_cartao_ler((select cod from aurc6)) ? 'pedidos'),
  'aura 1.6: quem lê vê o total de avaliações (antes do lote), sem nota e sem os pedidos');
reset role;
set role authenticated;
set request.jwt.claim.sub = '54000000-0000-0000-0000-000000000003';
select pg_temp.ok((aur_meu_cartao() ->> 'pedidos')::int = 2,
  'aura 1.6: pedidos = leituras do QR, 1 por aparelho por dia; o dono e a leitura sem aparelho não contam');
reset role;
reset request.jwt.claim.sub;
select pg_temp.ok(not exists (select 1 from aur_leituras where chave ~ 'aparelho'), 'aura 1.6: a leitura fica só em hash');
-- ---------------------------------------------------------------- NVAura 1.7: gestão (só equipe Nervia) e moderação
set role authenticated;
set request.jwt.claim.sub = '54000000-0000-0000-0000-000000000003';
select pg_temp.erro2($$select aur_admin_painel(30)$$, 'equipe Nervia', 'aura 1.7: gestão recusada para quem não é da equipe Nervia');
select pg_temp.erro2($$select aur_admin_bloquear('54000000-0000-0000-0000-000000000003', true, 'teste de abuso')$$, 'equipe Nervia', 'aura 1.7: moderação recusada para quem não é da equipe Nervia');
reset role;
set role anon;
reset request.jwt.claim.sub;
select pg_temp.erro2($$select aur_admin_painel(30)$$, 'permission denied', 'aura 1.7: sem login não chega na gestão');
reset role;
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
create temp table aurg as select aur_admin_painel(30) p;
reset role;
select pg_temp.ok((select (p -> 'pessoas' ->> 'cartoes')::int = (select count(*) from aur_cartoes)
    and (p -> 'avaliacoes' ->> 'total')::int = (select count(*) from aur_notas)
    and (p -> 'pedidos' ->> 'total')::int = (select count(*) from aur_leituras)
    and jsonb_array_length(p -> 'por_dia') = 30 and jsonb_array_length(p -> 'avaliacoes' -> 'estrelas') = 5
    and p -> 'cartoes' -> 0 ->> 'id' ~ '^AU#[0-9A-F]{6}$' from aurg),
  'aura 1.7: painel com pessoas, avaliações, pedidos, 30 dias, estrelas e o ID da gestão');
select pg_temp.ok((select not (p::text ~ 'codigo|marca|chave') from aurg), 'aura 1.7: o painel não traz QR, marca do aparelho nem chave');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.erro2($$select aur_admin_bloquear('54000000-0000-0000-0000-000000000003', true, 'x')$$, 'motivo', 'aura 1.7: bloquear exige motivo');
select aur_admin_bloquear('54000000-0000-0000-0000-000000000003', true, 'nome ofensivo');
reset role;
set role anon;
reset request.jwt.claim.sub;
select pg_temp.ok((aur_cartao_ler((select cod from aurc6)) ->> 'bloqueado')::boolean and aur_cartao_ler((select cod from aurc6)) -> 'nome' is null,
  'aura 1.7: cartão bloqueado não mostra nome nem foto para quem lê o QR');
select pg_temp.erro2($$select aur_avaliar((select cod from aurc6), 'aparelho-leitor-00009', 4)$$, 'indisponível', 'aura 1.7: cartão bloqueado não recebe avaliação');
reset role;
set role authenticated;
set request.jwt.claim.sub = '54000000-0000-0000-0000-000000000003';
select pg_temp.ok((aur_meu_cartao() ->> 'bloqueado')::boolean and aur_meu_cartao() ->> 'bloqueado_motivo' = 'nome ofensivo', 'aura 1.7: o dono vê que está bloqueado e o motivo');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select aur_admin_bloquear('54000000-0000-0000-0000-000000000003', false, '');
select aur_cartao_salvar('Admin com cartão', 'data:image/webp;base64,AAAA');
select aur_admin_tirar_foto('00000000-0000-0000-0000-00000000000a', 'foto de teste');
reset role;
select pg_temp.ok((select not bloqueado from aur_cartoes where user_id = '54000000-0000-0000-0000-000000000003')
    and (select foto is null from aur_cartoes where user_id = '00000000-0000-0000-0000-00000000000a')
    and (select count(*) = 1 from auditoria where acao = 'aura_cartao_bloqueado' and detalhes ->> 'motivo' = 'nome ofensivo')
    and exists (select 1 from auditoria where acao = 'aura_cartao_desbloqueado') and exists (select 1 from auditoria where acao = 'aura_foto_retirada'),
  'aura 1.7: desbloquear, tirar foto e tudo na auditoria com o motivo');
select pg_temp.ok(exists (select 1 from apps where id = 'aura' and url = '/apps/aura/' and situacao = 'oculto'), 'aura 1.7: app de gestão na Área do Cliente, fora da vitrine');
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- NVAura 1.8: denúncias
set role authenticated;
set request.jwt.claim.sub = '54000000-0000-0000-0000-000000000003';
select aur_cartao_salvar('Caio', 'data:image/webp;base64,BBBB');
reset role;
set role anon;
reset request.jwt.claim.sub;
select pg_temp.erro2($$select aur_denunciar((select cod from aurc6), 'aparelho-denuncia-0001', 'xyz')$$, 'motivo', 'aura 1.8: denúncia exige motivo válido');
select pg_temp.erro2($$select aur_denunciar((select cod from aurc6), 'aparelho-denuncia-0001', 'outro', '  ')$$, 'Conte', 'aura 1.8: "outro" exige o texto');
select aur_denunciar((select cod from aurc6), 'aparelho-denuncia-0001', 'foto', 'foto de nudez');
select pg_temp.erro2($$select aur_denunciar((select cod from aurc6), 'aparelho-denuncia-0001', 'nome')$$, 'já denunciou', 'aura 1.8: 1 denúncia por celular por cartão por dia');
select aur_denunciar((select cod from aurc6), 'aparelho-denuncia-0002', 'foto');
select pg_temp.ok(aur_cartao_ler((select cod from aurc6)) ->> 'foto' = 'data:image/webp;base64,BBBB', 'aura 1.8: com 2 denúncias a foto continua');
select aur_denunciar((select cod from aurc6), 'aparelho-denuncia-0003', 'foto');
select pg_temp.ok(aur_cartao_ler((select cod from aurc6)) -> 'foto' = 'null'::jsonb, 'aura 1.8: com 3 denúncias de foto, a foto some do cartão');
reset role;
select pg_temp.ok(not exists (select 1 from information_schema.columns where table_name = 'aur_denuncias' and column_name in ('user_id','autor','marca','ip','em','criado_em'))
  and not exists (select 1 from aur_denunciados where chave ~ 'aparelho'), 'aura 1.8: a denúncia não guarda quem denunciou');
set role authenticated;
set request.jwt.claim.sub = '54000000-0000-0000-0000-000000000003';
select pg_temp.ok((aur_meu_cartao() ->> 'foto_oculta')::boolean and aur_meu_cartao() -> 'foto' = 'null'::jsonb, 'aura 1.8: o dono vê que a foto está em revisão');
select pg_temp.erro2($$select aur_admin_denuncias()$$, 'equipe Nervia', 'aura 1.8: denúncias só para a equipe Nervia');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.ok((select (d -> 'abertas' -> 0 ->> 'foto_n')::int = 3 and d -> 'abertas' -> 0 -> 'textos' -> 0 ->> 'texto' = 'foto de nudez' and (d -> 'abertas' -> 0 ->> 'foto_oculta')::boolean
  from (select aur_admin_denuncias() d) x), 'aura 1.8: a gestão vê as 3 denúncias, o texto e a foto escondida');
select aur_admin_denuncia_resolver('54000000-0000-0000-0000-000000000003', 'manter', '');
select pg_temp.ok(jsonb_array_length(aur_admin_denuncias() -> 'abertas') = 0 and aur_admin_denuncias() -> 'resolvidas' -> 0 ->> 'resolucao' = 'mantido',
  'aura 1.8: manter resolve as denúncias');
reset role;
select pg_temp.ok((select not foto_oculta and foto is not null from aur_cartoes where user_id = '54000000-0000-0000-0000-000000000003')
  and exists (select 1 from auditoria where acao = 'aura_denuncia_resolvida' and detalhes ->> 'acao' = 'manter'), 'aura 1.8: manter devolve a foto, com auditoria');
-- trocar a foto encerra as denúncias de foto abertas
delete from aur_denunciados where true;
set role anon;
select aur_denunciar((select cod from aurc6), 'aparelho-denuncia-0001', 'foto');
reset role;
set role authenticated;
set request.jwt.claim.sub = '54000000-0000-0000-0000-000000000003';
select aur_cartao_salvar('Caio', 'data:image/webp;base64,CCCC');
reset role;
select pg_temp.ok(not exists (select 1 from aur_denuncias where alvo = '54000000-0000-0000-0000-000000000003' and resolvida_em is null)
  and exists (select 1 from aur_denuncias where resolucao = 'foto trocada'), 'aura 1.8: o dono trocar a foto encerra as denúncias de foto');
reset request.jwt.claim.sub;

-- ---------------------------------------------------------------- Financeiro Nervia (fin_)
reset role;
select pg_temp.ok((select situacao = 'oculto' and manual_url = '/apps/financeiro/ajuda/manual.html' from apps where id = 'financeiro'), 'financeiro: app oculto, com cartão e manual');
select pg_temp.ok((select count(*) = 3 from fin_contas) and exists (select 1 from fin_contas where tipo = 'cartao_pessoal'), 'financeiro: 3 contas iniciais, com o cartão pessoal');
select pg_temp.ok((select ctr_empresa_id from fin_config) = (select id from ctr_empresas where nome = 'Nervia'), 'financeiro: a empresa do Contratos é a Nervia');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 0 from fin_contas) and (select count(*) = 0 from fin_movimentos_v), 'financeiro: cliente não lê nada do financeiro');
select pg_temp.erro2($$select fin_custo_salvar('{"nome":"X","valor":1}')$$, 'equipe Nervia', 'financeiro: cliente não grava custo');
select pg_temp.erro2($$select * from fin_saldos()$$, 'equipe Nervia', 'financeiro: cliente não vê saldos');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select pg_temp.erro2($$insert into fin_custos (nome, valor, desde) values ('X', 1, current_date)$$, 'permission', 'financeiro: a tela não grava direto na tabela');
select pg_temp.erro2($$update fin_contas set saldo_inicial = 1$$, 'permission', 'financeiro: nem altera conta direto');
-- custos recorrentes
select pg_temp.erro2($$select fin_custo_salvar('{"nome":"Google","valor":10,"moeda":"USD"}')$$, 'câmbio', 'financeiro: custo em dólar exige câmbio');
select set_config('fin.c1', fin_custo_salvar('{"nome":"Supabase Pro","fornecedor":"Supabase","grupo":"Plataforma","moeda":"USD","valor":25,"cambio":5.5,"periodicidade":"mensal","desde":"2026-10-13"}')::text, false);
select set_config('fin.c2', fin_custo_salvar('{"nome":"Domínio nvaura.com.br","grupo":"Plataforma","valor":40,"periodicidade":"anual","desde":"2026-11-25"}')::text, false);
select set_config('fin.c3', fin_custo_salvar('{"nome":"Contador","grupo":"Administrativo","plataforma":false,"valor":300,"desde":"2026-01-01"}')::text, false);
select set_config('fin.c4', fin_custo_salvar('{"nome":"Google Cloud","grupo":"Buscador","moeda":"USD","valor":10,"cambio":5.2502,"iof":3.5,"desde":"2026-10-13"}')::text, false);
select pg_temp.ok((select valor_brl = 54.34 and mensal_brl = 54.34 from fin_custos where id = current_setting('fin.c4')::bigint), 'financeiro: dólar com IOF = valor × câmbio × 1,035 (como a planilha)');
select pg_temp.ok((select valor_brl = 137.50 and mensal_brl = 137.50 from fin_custos where id = current_setting('fin.c1')::bigint)
  and (select mensal_brl = 3.33 from fin_custos where id = current_setting('fin.c2')::bigint), 'financeiro: equivalente mensal (US$ × câmbio; anual ÷ 12)');
select pg_temp.ok((select sum(mensal_brl) from fin_custos where plataforma) = 140.83 + 54.34, 'financeiro: custo da plataforma soma os marcados (Plataforma e Buscador), não o custo da empresa');
select fin_custo_salvar(jsonb_build_object('id', current_setting('fin.c1')::bigint, 'cambio', 5.8, 'motivo', 'câmbio de novembro'));
select fin_custo_salvar(jsonb_build_object('id', current_setting('fin.c1')::bigint, 'cambio', 5.8));
select pg_temp.ok((select count(*) = 2 from fin_custos_hist where custo_id = current_setting('fin.c1')::bigint)
  and (select antes = '{"cambio": 5.5}'::jsonb and depois = '{"cambio": 5.8}'::jsonb and motivo = 'câmbio de novembro' from fin_custos_hist where custo_id = current_setting('fin.c1')::bigint and antes is not null),
  'financeiro: histórico do custo só com o que mudou (salvar igual não grava)');
reset role;
select pg_temp.erro2($$update fin_custos_hist set motivo = 'x'$$, 'somente inclusão', 'financeiro: histórico de custos é somente inclusão');
select pg_temp.erro2($$delete from fin_custos$$, 'Não se apaga', 'financeiro: custo não se apaga');
select pg_temp.ok(exists (select 1 from auditoria where acao = 'financeiro_custo_alterado' and (detalhes -> 'depois' ->> 'cambio')::numeric = 5.8), 'financeiro: auditoria do custo');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
-- contas: saldo desde 01/01/2026
select fin_conta_salvar(jsonb_build_object('id', id, 'saldo_inicial', case when tipo = 'banco' then 1000 else 0 end, 'saldo_inicial_em', '2026-01-01')) from fin_contas;
select set_config('fin.nu', (select id::text from fin_contas where tipo = 'banco'), false);
select set_config('fin.cartao', (select id::text from fin_contas where tipo = 'cartao_pessoal'), false);
select set_config('fin.ctr', coalesce((select sum(valor_pago) from ctr_cobrancas where empresa_id = current_setting('ctr.nervia')::bigint and pago_em between '2026-01-01' and current_date), 0)::text, false);
select pg_temp.ok((select saldo from fin_saldos() where conta_id = current_setting('fin.nu')::bigint) = 1000 + current_setting('fin.ctr')::numeric,
  'financeiro: saldo do Nubank = saldo inicial + recebimentos do Contratos');
-- conta a pagar recorrente (mensal, fim do mês)
select set_config('fin.l1', fin_lancamento_salvar(jsonb_build_object('tipo', 'pagar', 'descricao', 'DAS', 'vencimento', '2026-01-31', 'valor', 250,
  'recorrencia', 'mensal', 'conta_id', current_setting('fin.nu')::bigint, 'categoria_id', (select id from fin_categorias where nome = 'Impostos')))::text, false);
select pg_temp.erro2($$select fin_lancamento_pagar(current_setting('fin.l1')::bigint, current_date + 1, 250, current_setting('fin.nu')::bigint)$$, 'futura', 'financeiro: pagamento com data futura recusado');
select fin_lancamento_pagar(current_setting('fin.l1')::bigint, '2026-02-02', 251.30, current_setting('fin.nu')::bigint, 'com multa');
select pg_temp.ok((select vencimento = '2026-02-28' and valor = 250 and pago_em is null and serie_id = current_setting('fin.l1')::bigint from fin_lancamentos
  where serie_id = current_setting('fin.l1')::bigint and id <> current_setting('fin.l1')::bigint), 'financeiro: a baixa gera a próxima da série (31/01 → 28/02)');
select pg_temp.erro2($$select fin_lancamento_pagar(current_setting('fin.l1')::bigint, '2026-02-02', 1, current_setting('fin.nu')::bigint)$$, 'já foi baixado', 'financeiro: não baixa duas vezes');
select pg_temp.erro2($$select fin_lancamento_salvar(jsonb_build_object('id', current_setting('fin.l1')::bigint, 'valor', 1))$$, 'desfaça a baixa', 'financeiro: baixado não se altera');
select pg_temp.erro2($$select fin_lancamento_desfazer(current_setting('fin.l1')::bigint, 'x')$$, 'motivo', 'financeiro: desfazer exige motivo');
select fin_lancamento_desfazer(current_setting('fin.l1')::bigint, 'paguei pela conta errada');
select fin_lancamento_pagar(current_setting('fin.l1')::bigint, '2026-02-02', 251.30, current_setting('fin.nu')::bigint);
select pg_temp.ok((select count(*) = 2 from fin_lancamentos where serie_id = current_setting('fin.l1')::bigint), 'financeiro: baixar de novo não duplica a próxima');
select pg_temp.ok((select saldo from fin_saldos() where conta_id = current_setting('fin.nu')::bigint) = 1000 + current_setting('fin.ctr')::numeric - 251.30, 'financeiro: o pagamento sai do saldo');
-- custo → conta a pagar com a recorrência do custo; a próxima usa o valor atual do custo
select set_config('fin.l2', fin_custo_gerar_conta(current_setting('fin.c2')::bigint, '2026-11-25')::text, false);
select pg_temp.erro2($$select fin_custo_gerar_conta(current_setting('fin.c2')::bigint, '2026-12-25')$$, 'já tem uma conta', 'financeiro: um custo, uma conta aberta');
select fin_custo_salvar(jsonb_build_object('id', current_setting('fin.c2')::bigint, 'valor', 45, 'motivo', 'reajuste'));
select fin_lancamento_pagar(current_setting('fin.l2')::bigint, '2026-11-25', 40, current_setting('fin.nu')::bigint);
select pg_temp.ok((select vencimento = '2027-11-25' and valor = 45 and custo_id = current_setting('fin.c2')::bigint from fin_lancamentos
  where serie_id = current_setting('fin.l2')::bigint and pago_em is null), 'financeiro: custo anual gera a conta do ano seguinte, pelo valor atual');
-- cancelar
select set_config('fin.l3', fin_lancamento_salvar(jsonb_build_object('tipo', 'receber', 'descricao', 'Consultoria avulsa', 'vencimento', '2026-12-10', 'valor', 800))::text, false);
select pg_temp.erro2($$select fin_lancamento_cancelar(current_setting('fin.l3')::bigint, '')$$, 'motivo', 'financeiro: cancelar exige motivo');
select fin_lancamento_cancelar(current_setting('fin.l3')::bigint, 'cliente desistiu');
select pg_temp.erro2($$select fin_lancamento_pagar(current_setting('fin.l3')::bigint, current_date, 800, current_setting('fin.nu')::bigint)$$, 'cancelado', 'financeiro: cancelado não recebe baixa');
reset role;
select pg_temp.erro2($$delete from fin_lancamentos$$, 'Não se apaga', 'financeiro: lançamento não se apaga');
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
-- cartão pessoal: compra lançada já paga → a Nervia deve ao Marco; reembolso por transferência
select fin_lancamento_salvar(jsonb_build_object('tipo', 'pagar', 'descricao', 'Google Workspace', 'vencimento', '2026-11-10', 'valor', 120,
  'pago_em', '2026-11-10', 'conta_pago_id', current_setting('fin.cartao')::bigint));
select pg_temp.ok((select saldo from fin_saldos() where conta_id = current_setting('fin.cartao')::bigint) = -120, 'financeiro: compra no cartão pessoal = a Nervia deve ao Marco');
select pg_temp.erro2($$select fin_transferir(jsonb_build_object('de_conta', current_setting('fin.nu')::bigint, 'para_conta', current_setting('fin.nu')::bigint, 'valor', 1))$$, 'mesma', 'financeiro: transferência para a mesma conta recusada');
select set_config('fin.t1', fin_transferir(jsonb_build_object('de_conta', current_setting('fin.nu')::bigint, 'para_conta', current_setting('fin.cartao')::bigint, 'valor', 120, 'data', '2026-11-20', 'descricao', 'Reembolso ao Marco'))::text, false);
select pg_temp.ok((select saldo from fin_saldos() where conta_id = current_setting('fin.cartao')::bigint) = 0
  and (select saldo from fin_saldos() where conta_id = current_setting('fin.nu')::bigint) = 1000 + current_setting('fin.ctr')::numeric - 251.30 - 40 - 120,
  'financeiro: reembolso zera o cartão e sai do Nubank');
select fin_transferencia_cancelar(current_setting('fin.t1')::bigint, 'lançada em dobro');
select pg_temp.ok((select saldo from fin_saldos() where conta_id = current_setting('fin.cartao')::bigint) = -120, 'financeiro: transferência cancelada sai do saldo');
-- acertar saldo
select pg_temp.erro2($$select fin_saldo_acertar(current_setting('fin.nu')::bigint, current_date, 5000, '')$$, 'motivo', 'financeiro: acerto exige motivo');
select pg_temp.ok(fin_saldo_acertar(current_setting('fin.nu')::bigint, current_date, 5000, 'conferido com o app do banco')
  = 5000 - (1000 + current_setting('fin.ctr')::numeric - 251.30 - 40), 'financeiro: acerto devolve a diferença');
select pg_temp.ok((select saldo from fin_saldos() where conta_id = current_setting('fin.nu')::bigint) = 5000, 'financeiro: depois do acerto o saldo é o do banco');
-- movimentos: transferência e acerto fora do resultado (tipo próprio)
select pg_temp.ok((select count(*) = 0 from fin_movimentos_v where tipo in ('pagar', 'receber') and origem in ('transferencia', 'ajuste')), 'financeiro: transferência e acerto não entram como receita/despesa');
reset role;
select pg_temp.erro2($$update fin_ajustes set motivo = 'x'$$, 'somente inclusão', 'financeiro: acerto de saldo é somente inclusão');
select pg_temp.erro2($$select _fin_carga('{"custos":[]}')$$, 'já há custos', 'financeiro: carga só com o app vazio');
select pg_temp.ok((select count(distinct acao) >= 9 from auditoria where acao like 'financeiro_%'), 'financeiro: ações gravadas na auditoria');

-- ---------------------------------------------------------------- Financeiro 1.1: extrato (OFX) e conciliação
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select pg_temp.ok((select count(*) = 0 from fin_extrato) and (select count(*) = 0 from fin_unidades), 'fin extrato: cliente não lê o extrato');
select pg_temp.erro2($$select fin_extrato_importar('{"conta_id":1,"linhas":[{"data":"2026-11-10","valor":-1,"chave":"x"}]}')$$, 'equipe Nervia', 'fin extrato: cliente não importa');
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
select set_config('fin.x1', fin_lancamento_salvar(jsonb_build_object('tipo', 'pagar', 'descricao', 'Claude', 'vencimento', '2026-11-09', 'valor', 129.90,
  'conta_id', current_setting('fin.nu')::bigint))::text, false);
select set_config('fin.x2', fin_lancamento_salvar(jsonb_build_object('tipo', 'receber', 'descricao', 'Venda avulsa', 'vencimento', '2026-11-12', 'valor', 500))::text, false);
select set_config('fin.imp1', fin_extrato_importar(jsonb_build_object('conta_id', current_setting('fin.nu')::bigint, 'arquivo', 'nubank-nov.ofx',
  'saldo_final', 4238.10, 'saldo_data', '2026-11-30', 'ctr_conta', 'nubank', 'linhas', jsonb_build_array(
  jsonb_build_object('data', '2026-11-10', 'valor', -129.90, 'descricao', 'Compra no débito - Claude.ai', 'fitid', 'F1', 'chave', 'k|1'),
  jsonb_build_object('data', '2026-11-11', 'valor', -12, 'descricao', 'Tarifa', 'fitid', 'F2', 'chave', 'k|2'),
  jsonb_build_object('data', '2026-11-12', 'valor', 500, 'descricao', 'Pix recebido Fulano', 'fitid', 'F3', 'chave', 'k|3', 'ctr_chave', 'nubank|2026-11-12|500.00|pix recebido fulano|1'),
  jsonb_build_object('data', '2026-11-20', 'valor', -120, 'descricao', 'Pix Marco', 'fitid', 'F4', 'chave', 'k|4'),
  jsonb_build_object('data', '2026-11-21', 'valor', -7.5, 'descricao', 'Estorno duplicado', 'fitid', 'F5', 'chave', 'k|5')))) ->> 'novos', false);
select pg_temp.ok(current_setting('fin.imp1') = '5' and (select count(*) = 5 from fin_extrato), 'fin extrato: importa entradas e saídas');
select pg_temp.ok((select ctr_extrato_id is not null from fin_extrato where fitid = 'F3')
  and exists (select 1 from ctr_extrato where chave = 'nubank|2026-11-12|500.00|pix recebido fulano|1' and empresa_id = current_setting('ctr.nervia')::bigint)
  and (select count(*) = 1 from fin_extrato where ctr_extrato_id is not null), 'fin extrato: a entrada da conta dos contratos vai também para o extrato do Contratos');
select pg_temp.ok((fin_extrato_importar(jsonb_build_object('conta_id', current_setting('fin.nu')::bigint, 'arquivo', 'de novo', 'linhas', jsonb_build_array(
  jsonb_build_object('data', '2026-11-10', 'valor', -129.90, 'descricao', 'texto diferente', 'fitid', 'F1', 'chave', 'outra'),
  jsonb_build_object('data', '2026-11-11', 'valor', -12, 'descricao', 'Tarifa', 'chave', 'k|2')))) ->> 'repetidos') = '2'
  and (select count(*) = 5 from fin_extrato), 'fin extrato: importar de novo não duplica (FITID ou chave)');
select pg_temp.ok((select saldo_final = 4238.10 and saldo_app is not null and novos = 5 from fin_extrato_importacoes where arquivo = 'nubank-nov.ofx'), 'fin extrato: guarda o saldo do banco e o do app');
-- ligar a uma conta a pagar em aberto = baixa com data, valor e conta do banco
select pg_temp.erro2($$select fin_extrato_ligar((select id from fin_extrato where fitid = 'F1'), current_setting('fin.x2')::bigint)$$, 'conta a pagar', 'fin extrato: saída só com conta a pagar');
select pg_temp.erro2($$select fin_extrato_ligar((select id from fin_extrato where fitid = 'F2'), current_setting('fin.x1')::bigint)$$, 'observação', 'fin extrato: valor diferente exige observação');
select fin_extrato_ligar((select id from fin_extrato where fitid = 'F1'), current_setting('fin.x1')::bigint);
select pg_temp.ok((select pago_em = '2026-11-10' and valor_pago = 129.90 and conta_pago_id = current_setting('fin.nu')::bigint from fin_lancamentos where id = current_setting('fin.x1')::bigint)
  and (select vinculo = 'baixa' from fin_extrato where fitid = 'F1'), 'fin extrato: ligar dá a baixa com a data do banco');
select pg_temp.erro2($$select fin_extrato_ligar((select id from fin_extrato where fitid = 'F1'), current_setting('fin.x1')::bigint)$$, 'já foi conferida', 'fin extrato: linha conferida não liga de novo');
-- lançar o que não estava previsto
select fin_extrato_lancar((select id from fin_extrato where fitid = 'F2'), jsonb_build_object('descricao', 'Tarifa do banco', 'categoria_id', (select id from fin_categorias where nome = 'Bancos e tarifas')));
select pg_temp.ok((select l.pago_em = '2026-11-11' and l.valor_pago = 12 and l.tipo = 'pagar' and e.vinculo = 'lancado' from fin_extrato e join fin_lancamentos l on l.id = e.lancamento_id where e.fitid = 'F2'),
  'fin extrato: lançar cria a despesa já paga');
-- entrada avulsa ligada ao recebimento previsto
select fin_extrato_ligar((select id from fin_extrato where fitid = 'F3'), current_setting('fin.x2')::bigint);
select pg_temp.ok((select pago_em = '2026-11-12' from fin_lancamentos where id = current_setting('fin.x2')::bigint), 'fin extrato: entrada dá baixa no recebimento avulso');
-- transferência para o cartão pessoal (reembolso ao Marco)
select set_config('fin.sc', (select saldo::text from fin_saldos() where conta_id = current_setting('fin.cartao')::bigint), false);
select fin_extrato_transferir((select id from fin_extrato where fitid = 'F4'), current_setting('fin.cartao')::bigint);
select pg_temp.ok((select saldo from fin_saldos() where conta_id = current_setting('fin.cartao')::bigint) = current_setting('fin.sc')::numeric + 120
  and (select vinculo = 'transferencia' from fin_extrato where fitid = 'F4'), 'fin extrato: Pix ao Marco vira transferência para o cartão pessoal');
-- ignorar e desfazer
select pg_temp.erro2($$select fin_extrato_ignorar((select id from fin_extrato where fitid = 'F5'), 'x')$$, 'motivo', 'fin extrato: ignorar exige motivo');
select fin_extrato_ignorar((select id from fin_extrato where fitid = 'F5'), 'estornado no mesmo dia');
select fin_extrato_desfazer((select id from fin_extrato where fitid = 'F5'), 'era um gasto real');
select pg_temp.ok((select vinculo = '' and ignorado_motivo = '' from fin_extrato where fitid = 'F5'), 'fin extrato: desfazer o "não conta"');
select fin_extrato_desfazer((select id from fin_extrato where fitid = 'F2'), 'categoria errada');
select pg_temp.ok((select vinculo = '' from fin_extrato where fitid = 'F2')
  and exists (select 1 from fin_lancamentos where descricao = 'Tarifa do banco' and cancelado_em is not null and pago_em is null), 'fin extrato: desfazer o lançado cancela o lançamento');
select fin_extrato_desfazer((select id from fin_extrato where fitid = 'F4'), 'não era reembolso');
select pg_temp.ok((select saldo from fin_saldos() where conta_id = current_setting('fin.cartao')::bigint) = current_setting('fin.sc')::numeric, 'fin extrato: desfazer a transferência criada a cancela');
-- baixa desfeita pela ficha do lançamento solta a linha do extrato
select fin_lancamento_desfazer(current_setting('fin.x1')::bigint, 'paguei no cartão, não no banco');
select pg_temp.ok((select vinculo = '' and lancamento_id is null from fin_extrato where fitid = 'F1'), 'fin extrato: desfazer a baixa na ficha devolve a linha para "a conferir"');
-- já baixado à mão na mesma conta: só liga
select fin_lancamento_pagar(current_setting('fin.x1')::bigint, '2026-11-09', 129.90, current_setting('fin.nu')::bigint);
select fin_extrato_ligar((select id from fin_extrato where fitid = 'F1'), current_setting('fin.x1')::bigint);
select pg_temp.ok((select vinculo = 'ligado' from fin_extrato where fitid = 'F1') and (select pago_em = '2026-11-09' from fin_lancamentos where id = current_setting('fin.x1')::bigint),
  'fin extrato: lançamento já pago é só ligado (a data da baixa fica)');
select pg_temp.erro2($$select fin_extrato_contratos((select id from fin_extrato where fitid = 'F2'), array[1]::bigint[])$$, 'extrato do Contratos', 'fin extrato: saída não vai para o Contratos');
-- unidades cobradas
select pg_temp.erro2($$select fin_unidades_salvar('notas', -1)$$, 'quantidade', 'fin unidades: quantidade não negativa');
select fin_unidades_salvar('notas', 3, 'Linum, Itaipu e Nervia');
select fin_unidades_salvar('notas', 4);
select pg_temp.ok((select quantidade = 4 and obs = 'Linum, Itaipu e Nervia' from fin_unidades where item_id = 'notas'), 'fin unidades: grava a quantidade cobrada');
reset role;
select pg_temp.erro2($$delete from fin_extrato$$, 'Não se apaga', 'fin extrato: linha do extrato não se apaga');
select pg_temp.erro2($$update fin_extrato_importacoes set novos = 0$$, 'somente inclusão', 'fin extrato: importação é somente inclusão');
select pg_temp.ok((select count(distinct acao) = 7 from auditoria where acao in ('financeiro_extrato_importado', 'financeiro_extrato_ligado', 'financeiro_extrato_lancado',
  'financeiro_extrato_transferencia', 'financeiro_extrato_ignorado', 'financeiro_extrato_desfeito', 'financeiro_unidades_alteradas')), 'fin extrato: auditoria de cada ação');

-- ---------------------------------------------------------------- linum 2.70: Gerencial → Contas a pagar
reset role; set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.ok(lin_ger_pagar_importar(jsonb_build_object('origem', 'nfe', 'arquivo', 'NF 2295556', 'contas', jsonb_build_array(
  jsonb_build_object('chave', 'nfe|35260000000000000000550010022955561000000001|001', 'fornecedor', 'EXCIM Importação e Exportação Ltda.', 'fornecedor_doc', '01.234.567/0001-89',
    'documento', '2295556', 'nfe_chave', '35260000000000000000550010022955561000000001', 'parcela', '001', 'vencimento', '2026-12-10', 'valor', '68.60'),
  jsonb_build_object('chave', 'nfe|35260000000000000000550010022955561000000001|002', 'fornecedor', 'EXCIM Importação e Exportação Ltda.', 'fornecedor_doc', '01234567000189',
    'documento', '2295556', 'parcela', '002', 'vencimento', '2027-01-10', 'valor', '68.60'))))->>'novos' = '2', 'linum pagar: importa as duplicatas da NF-e');
select pg_temp.ok((select count(*) = 2 and bool_and(fornecedor_doc = '01234567000189' and situacao = 'aberta' and origem = 'nfe') from lin_ger_pagar), 'linum pagar: CNPJ só dígitos, em aberto');
select pg_temp.ok((lin_ger_pagar_importar(jsonb_build_object('origem', 'nfe', 'contas', jsonb_build_array(
  jsonb_build_object('chave', 'nfe|35260000000000000000550010022955561000000001|001', 'fornecedor', 'EXCIM', 'vencimento', '2026-12-10', 'valor', 1)))))->>'repetidos' = '1'
  and (select count(*) = 2 from lin_ger_pagar), 'linum pagar: a mesma parcela não entra duas vezes');
select pg_temp.ok((lin_ger_pagar_importar(jsonb_build_object('origem', 'carga', 'contas', jsonb_build_array(
  jsonb_build_object('chave', 'painel|x1', 'fornecedor', 'Excim importacao', 'documento', '2295556', 'parcela', '2', 'vencimento', '2027-01-10', 'valor', '68.60'),
  jsonb_build_object('chave', 'painel|x2', 'fornecedor', 'Imobiliária Gralha Azul', 'documento', '', 'vencimento', '2026-10-05', 'valor', '5996.70',
    'situacao', 'paga', 'pago_em', '2026-10-05')))))->>'novos' = '1', 'linum pagar: carga reconhece a mesma NF e parcela do mesmo fornecedor');
select pg_temp.ok((select situacao = 'paga' and valor_pago = 5996.70 and pago_em = '2026-10-05' from lin_ger_pagar where chave = 'painel|x2'), 'linum pagar: carga traz a conta já paga');
select pg_temp.erro2($$select lin_ger_pagar_importar('{"origem":"nfe","contas":[{"fornecedor":"X","valor":10}]}')$$, 'vencimento', 'linum pagar: parcela sem vencimento recusada');
select pg_temp.erro2($$select lin_ger_pagar_importar('{"origem":"manual","contas":[{"fornecedor":"X","vencimento":"2026-12-01","valor":10}]}')$$, 'Origem', 'linum pagar: origem inválida');
select pg_temp.ok(lin_ger_pagar_salvar('{"fornecedor":"Imobiliária Gralha Azul","vencimento":"2027-01-31","valor":"5996.70","categoria":"Aluguel","historico":"Aluguel + condomínio","repetir":3}') = 3, 'linum pagar: conta à mão repetida por 3 meses');
select pg_temp.ok((select array_agg(vencimento order by vencimento) = array['2027-01-31','2027-02-28','2027-03-31']::date[] and count(distinct serie) = 1
  and array_agg(parcela order by vencimento) = array['1/3','2/3','3/3'] from lin_ger_pagar where origem = 'manual'), 'linum pagar: repetição mensal no fim do mês');
select pg_temp.ok(lin_ger_pagar_salvar('{"fornecedor":"Light","vencimento":"2026-12-15","valor":"412.37","categoria":"Energia","estimado":true,"repetir":2}') = 2, 'linum pagar: gera a recorrente');
select pg_temp.ok((select bool_and(estimado) and count(*) = 2 from lin_ger_pagar where fornecedor = 'Light'), 'linum pagar: recorrente com valor estimado (média)');
select lin_ger_pagar_salvar(jsonb_build_object('id', (select min(id) from lin_ger_pagar where fornecedor = 'Light'), 'fornecedor', 'Light', 'vencimento', '2026-12-15', 'valor', '398.10'));
select pg_temp.ok((select not estimado and valor = 398.10 from lin_ger_pagar where id = (select min(id) from lin_ger_pagar where fornecedor = 'Light')), 'linum pagar: informar o valor tira o estimado');
select pg_temp.erro2($$select lin_ger_pagar_salvar('{"fornecedor":"X","vencimento":"2027-01-01","valor":0}')$$, 'maior que zero', 'linum pagar: valor zero recusado');
select pg_temp.erro2($$select lin_ger_pagar_salvar('{"fornecedor":"X","vencimento":"2027-01-01","valor":1,"repetir":40}')$$, '1 a 36', 'linum pagar: repetir no máximo 36');
select lin_ger_pagar_salvar(jsonb_build_object('id', (select id from lin_ger_pagar where origem = 'manual' and vencimento = '2027-03-31'), 'fornecedor', 'Imobiliária Gralha Azul', 'vencimento', '2027-03-31', 'valor', '6100'));
select pg_temp.ok((select valor = 6100 and alterado_nome <> '' from lin_ger_pagar where origem = 'manual' and vencimento = '2027-03-31'), 'linum pagar: editar conta em aberto');
select pg_temp.erro2($$select lin_ger_pagar_salvar(jsonb_build_object('id', (select id from lin_ger_pagar where chave = 'painel|x2'), 'fornecedor', 'X', 'vencimento', '2026-10-05', 'valor', 1))$$, 'em aberto', 'linum pagar: conta paga não se altera');
select lin_ger_lancamento_incluir('{"data":"2026-11-20","descricao":"Pix EXCIM","valor":-137.20,"classe":"Insumos","observacao":"pago pela sócia"}');
select pg_temp.ok(lin_ger_pagar_baixa(jsonb_build_object('ids', (select jsonb_agg(id) from lin_ger_pagar where documento = '2295556'), 'pago_em', '2026-11-20',
  'lancamento_id', (select id from lin_ger_lancamentos where descricao = 'Pix EXCIM'))) = 2, 'linum pagar: baixa de duas parcelas pelo mesmo lançamento');
select pg_temp.ok((select bool_and(situacao = 'paga' and valor_pago = 68.60 and lancamento_id is not null) from lin_ger_pagar where documento = '2295556'), 'linum pagar: baixa grava data, valor e lançamento');
select pg_temp.erro2($$select lin_ger_pagar_baixa(jsonb_build_object('ids', (select jsonb_agg(id) from lin_ger_pagar where documento = '2295556'), 'pago_em', '2026-11-20'))$$, 'não está em aberto', 'linum pagar: não paga duas vezes');
select pg_temp.erro2($$select lin_ger_pagar_baixa(jsonb_build_object('ids', (select jsonb_agg(id) from lin_ger_pagar where origem = 'manual'), 'pago_em', '2099-01-01'))$$, 'futura', 'linum pagar: pagamento sem data futura');
select pg_temp.erro2($$select lin_ger_pagar_baixa(jsonb_build_object('ids', (select jsonb_agg(id) from lin_ger_pagar where origem = 'manual'), 'pago_em', '2026-11-20', 'valor_pago', 10))$$, 'uma conta', 'linum pagar: valor diferente só com uma conta');
select pg_temp.erro2($$select lin_ger_pagar_situacao((select min(id) from lin_ger_pagar where documento = '2295556'), 'reabrir', 'x')$$, 'motivo', 'linum pagar: reabrir exige motivo');
select lin_ger_pagar_situacao((select min(id) from lin_ger_pagar where documento = '2295556'), 'reabrir', 'baixa no lançamento errado');
select pg_temp.ok((select situacao = 'aberta' and pago_em is null and lancamento_id is null from lin_ger_pagar where id = (select min(id) from lin_ger_pagar where documento = '2295556')), 'linum pagar: reabrir limpa o pagamento');
select lin_ger_pagar_situacao((select id from lin_ger_pagar where origem = 'manual' and vencimento = '2027-03-31'), 'cancelar', 'contrato encerrado');
select pg_temp.ok((select situacao = 'cancelada' and cancelado_motivo = 'contrato encerrado' from lin_ger_pagar where origem = 'manual' and vencimento = '2027-03-31'), 'linum pagar: cancelar com motivo');
select pg_temp.erro2($$select lin_ger_pagar_situacao((select id from lin_ger_pagar where chave = 'painel|x2'), 'cancelar', 'por engano')$$, 'em aberto', 'linum pagar: conta paga não se cancela');
select pg_temp.erro2('update lin_ger_pagar set valor = 1', 'permission', 'linum pagar: a tela não altera a tabela direto');
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.ok((select count(*) = 0 from lin_ger_pagar), 'linum pagar: quem não é Dono não vê');
select pg_temp.erro2($$select lin_ger_pagar_salvar('{"fornecedor":"X","vencimento":"2027-01-01","valor":1}')$$, 'Somente o Dono', 'linum pagar: quem não é Dono não grava');
reset role;
select pg_temp.ok((select count(distinct acao) = 6 from auditoria where acao like 'linum_gerencial_pagar_%'), 'linum pagar: auditoria de todas as ações');
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select lin_ger_pagar_importar('{"origem":"nfe","contas":[{"chave":"nfe|EMI|1","fornecedor":"Linho Emissão","documento":"9","parcela":"1/1","vencimento":"2026-12-20","valor":10,"emissao":"2026-11-20"}]}');
select pg_temp.ok((select emissao = '2026-11-20' from lin_ger_pagar where chave = 'nfe|EMI|1'), 'linum pagar 2.71: grava a emissão da NF');

-- ======================================================== Linum 2.72: NFC-e (homologação primeiro)
reset role;
create temp table nfce_ids as select (select max(id) from lin_vendas where cancelada_em is null
  and exists (select 1 from lin_venda_itens i where i.venda_id = lin_vendas.id and i.variante_id is not null)) as venda;
grant select on nfce_ids to authenticated;
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000c', (select venda from nfce_ids), '')$$, 'Somente o Dono', 'nfce: vendedora não emite');
update lin_produtos set classificacao_id = null where id in (select va.produto_id from lin_venda_itens i join lin_variantes va on va.id = i.variante_id where i.venda_id = (select venda from nfce_ids));
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '')$$, 'sem NCM', 'nfce: peça sem NCM recusada antes de reservar número');
select pg_temp.ok((select proximo_homolog = 1 from lin_nfce_config where id = 1), 'nfce: recusa não gasta número');
update lin_produtos set classificacao_id = (select id from lin_classificacoes where length(ncm) = 8 order by ordem limit 1)
  where id in (select va.produto_id from lin_venda_itens i join lin_variantes va on va.id = i.variante_id where i.venda_id = (select venda from nfce_ids));
update lin_venda_itens set variante_id = (select variante_id from lin_venda_itens where venda_id = (select venda from nfce_ids) and variante_id is not null limit 1)
  where venda_id = (select venda from nfce_ids) and variante_id is null;
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '123')$$, '11 dígitos', 'nfce: CPF errado');
create temp table nfce_p as select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '123.456.789-09') as j;
select pg_temp.ok((select (j #>> '{nfce,numero}')::int = 1 and (j #>> '{nfce,serie}')::int = 2 and (j #>> '{nfce,ambiente}')::int = 2
  and length(j #>> '{nfce,cnf}') = 8 and j #>> '{nfce,dest_cpf}' = '12345678909' and jsonb_array_length(j -> 'itens') > 0
  and (j #>> '{itens,0,ncm}') ~ '^\d{8}$' from nfce_p), 'nfce: reserva o nº 1 da série 2 em homologação, com itens e NCM');
select pg_temp.ok((select proximo_homolog = 2 and proximo_producao = 1 from lin_nfce_config where id = 1), 'nfce: próximo número de homologação sobe; produção não');
select pg_temp.ok((select (_lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '') #>> '{nfce,numero}')::int = 1), 'nfce: tentativa sem resposta usa o mesmo número');
select pg_temp.ok((select tentativas = 2 and cnf = (select j #>> '{nfce,cnf}' from nfce_p) from lin_nfce where venda_id = (select venda from nfce_ids)), 'nfce: mesmo cNF na nova tentativa');
select _lin_nfce_gravar('00000000-0000-0000-0000-00000000000b', (select id from lin_nfce where venda_id = (select venda from nfce_ids)),
  '{"situacao":"rejeitada","cstat":"778","xmotivo":"Rejeição: NCM inexistente","chave":"33261246469501000112650020000000011123456789"}');
select pg_temp.ok((select (_lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '') #>> '{nfce,anterior}') = 'rejeitada'), 'nfce: rejeitada tenta de novo com o mesmo número');
select _lin_nfce_gravar('00000000-0000-0000-0000-00000000000b', (select id from lin_nfce where venda_id = (select venda from nfce_ids)),
  '{"situacao":"autorizada","cstat":"100","xmotivo":"Autorizado o uso da NF-e","protocolo":"333260000000001","chave":"33261246469501000112650020000000011123456789","xml":"<nfeProc/>","valor":"10"}');
select pg_temp.ok((select situacao = 'autorizada' and protocolo = '333260000000001' and autorizada_em is not null from lin_nfce where venda_id = (select venda from nfce_ids)), 'nfce: grava a autorização');
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '')$$, 'já tem NFC-e autorizada', 'nfce: não emite duas vezes a mesma venda');
select pg_temp.erro2($$select _lin_nfce_gravar('00000000-0000-0000-0000-00000000000b', (select id from lin_nfce where venda_id = (select venda from nfce_ids)), '{"situacao":"rejeitada"}')$$, 'já autorizada', 'nfce: autorizada não volta a rejeitada');
select _lin_nfce_gravar('00000000-0000-0000-0000-00000000000b', (select id from lin_nfce where venda_id = (select venda from nfce_ids)),
  '{"situacao":"cancelada","protocolo":"333260000000002","motivo":"Cliente pediu com outro CPF"}');
select pg_temp.ok((select situacao = 'cancelada' and cancel_protocolo = '333260000000002' from lin_nfce where venda_id = (select venda from nfce_ids)), 'nfce: grava o cancelamento');
select pg_temp.ok((select (_lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '') #>> '{nfce,numero}')::int = 2), 'nfce: depois de cancelada, nova nota com o número seguinte');
select pg_temp.erro2('delete from lin_nfce', 'não se apaga', 'nfce: nota não se apaga');
select pg_temp.ok((select count(distinct acao) = 3 from auditoria where acao in ('linum_nfce_rejeitada', 'linum_nfce_autorizada', 'linum_nfce_cancelada')), 'nfce: auditoria de rejeição, autorização e cancelamento');
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.ok((select count(*) = 2 from lin_nfce), 'nfce: Dono vê as notas');
select pg_temp.erro2($$select lin_nfce_config_salvar('{"proximo_homolog":1}')$$, 'não pode voltar', 'nfce: número não volta para trás');
select pg_temp.erro2($$select lin_nfce_config_salvar('{"ambiente":1}')$$, 'preencha IE', 'nfce: produção exige IE e endereço');
select pg_temp.erro2($$select lin_nfce_config_salvar('{"uf":"SP"}')$$, 'só sai pelo RJ', 'nfce: só RJ');
select lin_nfce_config_salvar('{"ie":"12.345.678","razao":"LINUM ROUPAS DE LINHO LTDA","logradouro":"Rua Teste","numero":"10","bairro":"Ipanema","cep":"22410-000"}');
select pg_temp.ok((select ie = '12345678' and cep = '22410000' and ambiente = 2 from lin_nfce_config where id = 1), 'nfce: Dono salva a configuração (só dígitos)');
select pg_temp.erro2('update lin_nfce_config set ambiente = 1', 'permission', 'nfce: tela não altera a configuração direto');
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', 1, '')$$, 'permission', 'nfce: tela não chama a função da emissão');
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.ok((select count(*) = 0 from lin_nfce) and (select count(*) = 0 from lin_nfce_config), 'nfce: vendedora não vê notas nem configuração');
select pg_temp.erro2($$select lin_nfce_config_salvar('{"ie":"1"}')$$, 'Somente o Dono', 'nfce: vendedora não configura');
reset role;
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'linum_nfce_config'), 'nfce: auditoria da configuração');
-- 2.73: observações
select pg_temp.ok((select (_lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '', '  Troca em   30 dias ', 'cliente pediu por WhatsApp')
  #>> '{nfce,obs_nota}') = 'Troca em 30 dias'), 'nfce 2.73: observação na nota vai para a função (espaços limpos)');
select pg_temp.ok((select obs_interna = 'cliente pediu por WhatsApp' from lin_nfce where venda_id = (select venda from nfce_ids) and situacao <> 'cancelada'), 'nfce 2.73: observação interna gravada');
select pg_temp.ok((select (_lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '') #>> '{nfce,numero}') is not null), 'nfce 2.73: chamada antiga (3 argumentos) continua valendo');
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select lin_nfce_obs_salvar((select max(id) from lin_nfce), 'levou a nota impressa');
select pg_temp.ok((select obs_interna = 'levou a nota impressa' from lin_nfce where id = (select max(id) from lin_nfce)), 'nfce 2.73: Dono edita a observação interna');
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2($$select lin_nfce_obs_salvar(1, 'x')$$, 'Somente o Dono', 'nfce 2.73: vendedora não edita a observação');
reset role;
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'linum_nfce_obs'), 'nfce 2.73: auditoria da observação interna');
-- 2.73: CFOP produção própria × revenda
select pg_temp.ok((select bool_and(revenda) from lin_classificacoes where tipo_peca ilike 'Bolsa%' or tipo_peca ilike 'Bijuteria%')
  and (select not bool_or(revenda) from lin_classificacoes where grupo like 'Feminino%'), 'nfce cfop: bolsa e bijuteria = revenda; roupas = produção própria');
select pg_temp.ok((select cfop = '5101' and cfop_revenda = '5102' from lin_nfce_config where id = 1), 'nfce cfop: produção própria 5101 e revenda 5102');
update lin_produtos set classificacao_id = (select id from lin_classificacoes where tipo_peca ilike 'Bolsa%' order by ordem limit 1)
  where id = (select va.produto_id from lin_venda_itens i join lin_variantes va on va.id = i.variante_id where i.venda_id = (select venda from nfce_ids) limit 1);
select pg_temp.ok((select bool_or((x->>'revenda')::boolean) from jsonb_array_elements(_lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '') -> 'itens') x),
  'nfce cfop: peça com classificação de revenda vai marcada para a nota');
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.erro2($$select lin_nfce_config_salvar('{"cfop_revenda":"6102"}')$$, 'começando por 5', 'nfce cfop: só CFOP de venda dentro do estado');
select lin_nfce_config_salvar('{"cfop_revenda":"5405"}');
select pg_temp.ok((select cfop_revenda = '5405' from lin_nfce_config where id = 1), 'nfce cfop: Dono troca o CFOP de revenda');
reset role;
-- ======================================================== Linum 2.75: tributos aproximados (IBPT) e inutilização
select pg_temp.ok((select j -> 'ibpt' = 'null'::jsonb and j #> '{itens,0,ibpt}' = 'null'::jsonb
  from (select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '') j) x), 'nfce ibpt: homologação sem tabela sai sem os tributos');
update lin_nfce_config set ambiente = 1 where id = 1;
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '')$$, 'importe a tabela do IBPT', 'nfce ibpt: produção exige a tabela');
select pg_temp.ok((select proximo_producao = 1 from lin_nfce_config where id = 1), 'nfce ibpt: recusa não gasta número de produção');
update lin_nfce_config set ambiente = 2 where id = 1;
create temp table ibpt_linhas as select jsonb_agg(jsonb_build_array(g::text, '', 'Produto ' || g, 13.45, 15.45, 20, 0)) as l from generate_series(10000000, 10000149) g;
grant select on ibpt_linhas to authenticated;
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.erro2($$select lin_ibpt_importar(jsonb_build_object('uf','SP','chave','A1','vigencia_inicio','2026-11-01','vigencia_fim','2027-04-30','linhas',(select l from ibpt_linhas)))$$, 'tem de ser a do RJ', 'nfce ibpt: só a tabela do RJ');
select pg_temp.erro2($$select lin_ibpt_importar('{"uf":"RJ","chave":"A1","vigencia_inicio":"2026-11-01","vigencia_fim":"2027-04-30","linhas":[["62063000","","x",1,1,1,0]]}')$$, 'poucas linhas', 'nfce ibpt: arquivo com poucas linhas recusado');
select pg_temp.erro2($$select lin_ibpt_importar(jsonb_build_object('uf','RJ','chave','','vigencia_inicio','2026-11-01','vigencia_fim','2027-04-30','linhas',(select l from ibpt_linhas)))$$, 'sem a chave', 'nfce ibpt: exige a chave do IBPT');
select pg_temp.ok((select jsonb_array_length(lin_ibpt_importar(jsonb_build_object('uf','RJ','versao','26.2.A','chave','A1B2C3','fonte','IBPT/empresometro.com.br',
  'vigencia_inicio','2026-11-01','vigencia_fim','2027-04-30','linhas',(select l from ibpt_linhas))) -> 'ncm_sem_aliquota') > 0), 'nfce ibpt: importa e avisa os NCMs das peças que a tabela não tem');
select pg_temp.ok((select count(*) = 150 from lin_ibpt), 'nfce ibpt: Dono vê a tabela importada');
reset role;
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '')$$, 'não tem o NCM', 'nfce ibpt: NCM fora da tabela recusado antes de enviar');
insert into ibpt_linhas select jsonb_agg(jsonb_build_array(regexp_replace(ncm, '\D', '', 'g'), '', 'Roupa', 13.45, 15.45, 20, 0))
  from (select distinct ncm from lin_classificacoes where length(regexp_replace(ncm, '\D', '', 'g')) = 8) n;
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select lin_ibpt_importar(jsonb_build_object('uf','RJ','versao','26.2.B','chave','A1B2C3','fonte','IBPT/empresometro.com.br','vigencia_inicio','2026-11-01',
  'vigencia_fim','2027-04-30','linhas',(select jsonb_agg(e) from ibpt_linhas, jsonb_array_elements(l) e)));
reset role;
select pg_temp.ok((select j #>> '{ibpt,chave}' = 'A1B2C3' and j #>> '{ibpt,versao}' = '26.2.B' and (j #>> '{itens,0,ibpt,federal}')::numeric = 13.45
  and (j #>> '{itens,0,ibpt,estadual}')::numeric = 20
  from (select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '') j) x), 'nfce ibpt: peças levam as alíquotas e a chave da tabela');
update lin_nfce_config set origem = '1' where id = 1;
select pg_temp.ok((select (_lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '') #>> '{itens,0,ibpt,federal}')::numeric = 15.45),
  'nfce ibpt: mercadoria importada usa a alíquota federal de importados');
update lin_nfce_config set origem = '0' where id = 1;
select pg_temp.ok((select count(*) = 2 from auditoria where acao = 'linum_ibpt_importado'), 'nfce ibpt: auditoria da importação');
select pg_temp.como('00000000-0000-0000-0000-00000000000c'); set role authenticated;
select pg_temp.ok((select count(*) = 0 from lin_ibpt), 'nfce ibpt: vendedora não vê a tabela');
select pg_temp.erro2($$select lin_ibpt_importar('{}')$$, 'Somente o Dono', 'nfce ibpt: vendedora não importa');
select pg_temp.erro2($$select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', null, 2, 50, 50, 'motivo comprido o bastante')$$, 'permission', 'nfce inut: tela não chama a reserva da inutilização');
reset role;
-- inutilização da nota recusada
create temp table inut_n as select id, numero from lin_nfce where venda_id = (select venda from nfce_ids) and situacao = 'enviando';
select pg_temp.erro2($$select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', (select id from inut_n), null, null, null, 'Nota recusada pela SEFAZ no teste')$$, 'sendo enviada', 'nfce inut: nota ainda enviando não inutiliza');
select _lin_nfce_gravar('00000000-0000-0000-0000-00000000000b', (select id from inut_n), '{"situacao":"rejeitada","cstat":"778","xmotivo":"teste"}');
select pg_temp.erro2($$select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000c', (select id from inut_n), null, null, null, 'Nota recusada pela SEFAZ no teste')$$, 'Somente o Dono', 'nfce inut: vendedora não inutiliza');
select pg_temp.erro2($$select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', (select id from inut_n), null, null, null, 'curta')$$, '15 caracteres', 'nfce inut: justificativa com 15 caracteres');
create temp table inut_p as select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', (select id from inut_n), null, null, null, '  Nota   recusada pela SEFAZ no teste') j;
select pg_temp.ok((select (j #>> '{inut,ini}')::int = (select numero from inut_n) and (j #>> '{inut,fim}')::int = (select numero from inut_n)
  and j #>> '{inut,motivo}' = 'Nota recusada pela SEFAZ no teste' from inut_p), 'nfce inut: pedido com o número da nota recusada');
select _lin_nfce_inut_gravar('00000000-0000-0000-0000-00000000000b', (select (j #>> '{inut,id}')::bigint from inut_p), '{"situacao":"homologada","cstat":"102","protocolo":"333260000000009","xml":"<procInutNFe/>"}');
select pg_temp.ok((select situacao = 'inutilizada' and inut_id is not null from lin_nfce where id = (select id from inut_n)), 'nfce inut: nota fica inutilizada');
select pg_temp.erro2($$select _lin_nfce_gravar('00000000-0000-0000-0000-00000000000b', (select id from inut_n), '{"situacao":"autorizada"}')$$, 'inutilizado', 'nfce inut: número inutilizado não vira nota');
select pg_temp.ok((select (_lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from nfce_ids), '') #>> '{nfce,numero}')::int > (select numero from inut_n)),
  'nfce inut: a venda emite de novo com outro número');
select pg_temp.erro2($$select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', (select id from inut_n), null, null, null, 'Nota recusada pela SEFAZ de novo')$$, 'recusada ou sem resposta', 'nfce inut: inutilizada não inutiliza de novo');
-- faixa sem nota no sistema
select pg_temp.erro2($$select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', null, 2, 1, 3, 'Faixa com notas do sistema dentro')$$, 'Há nota do sistema', 'nfce inut: faixa com nota do sistema recusada');
select pg_temp.erro2($$select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', null, 2, 500, 501, 'Faixa longe do próximo número')$$, 'passa muito', 'nfce inut: faixa longe do próximo número recusada');
create temp table inut_prox as select proximo_homolog as p from lin_nfce_config where id = 1;
create temp table inut_f as select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', null, 2, (select p from inut_prox), (select p + 2 from inut_prox), 'Números pulados por engano no teste') j;
select pg_temp.ok((select proximo_homolog = (select p + 3 from inut_prox) from lin_nfce_config where id = 1), 'nfce inut: faixa que alcança o próximo número reserva os números');
select _lin_nfce_inut_gravar('00000000-0000-0000-0000-00000000000b', (select (j #>> '{inut,id}')::bigint from inut_f), '{"situacao":"rejeitada","cstat":"241","xmotivo":"teste"}');
create temp table inut_f2 as select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', null, 2, (select p from inut_prox), (select p + 2 from inut_prox), 'Números pulados por engano no teste') j;
select pg_temp.ok((select count(*) = 1 from inut_f2), 'nfce inut: recusada pode pedir de novo');
select _lin_nfce_inut_gravar('00000000-0000-0000-0000-00000000000b', (select (j #>> '{inut,id}')::bigint from inut_f2), '{"situacao":"homologada","cstat":"102","protocolo":"333260000000010"}');
select pg_temp.erro2($$select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', null, 2, (select p + 1 from inut_prox), (select p + 1 from inut_prox), 'Número já inutilizado antes')$$, 'já foi inutilizada', 'nfce inut: não inutiliza duas vezes');
select pg_temp.erro2($$select _lin_nfce_inut_gravar('00000000-0000-0000-0000-00000000000b', (select (j #>> '{inut,id}')::bigint from inut_f2), '{"situacao":"rejeitada"}')$$, 'já homologada', 'nfce inut: homologada não muda');
select pg_temp.erro2('delete from lin_nfce_inut', 'não se apaga', 'nfce inut: pedido de inutilização não se apaga');
select pg_temp.ok((select count(*) = 2 from auditoria where acao = 'linum_nfce_inutilizada') and (select count(*) = 1 from auditoria where acao = 'linum_nfce_inutilizacao_recusada'),
  'nfce inut: auditoria das inutilizações e da recusa');
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.ok((select count(*) = 3 from lin_nfce_inut), 'nfce inut: Dono vê os pedidos');
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.ok((select count(*) = 0 from lin_nfce_inut), 'nfce inut: vendedora não vê os pedidos');
reset role;
-- ======================================================== Linum 2.78: etiqueta NF na lista de vendas (toda a equipe)
select _lin_nfce_gravar('00000000-0000-0000-0000-00000000000b', (select id from lin_nfce where venda_id = (select venda from nfce_ids) and situacao = 'enviando'),
  '{"situacao":"autorizada","cstat":"100","protocolo":"333260000000011"}');
create temp table nf_outra as select max(id) as venda from lin_vendas where id <> (select venda from nfce_ids);
grant select on nf_outra to authenticated;
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.ok((select count(*) = 1 from lin_vendas_com_nf(array[(select venda from nfce_ids), (select venda from nf_outra)])),
  'nfce 2.78: Dono vê qual venda tem NF (só a que tem)');
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.ok((select count(*) from lin_vendas_com_nf(array[(select venda from nfce_ids)])) =
  (select count(*) from lin_vendas where id = (select venda from nfce_ids)), 'nfce 2.78: vendedora vê a marca só nas vendas que ela vê');
select pg_temp.ok((select count(*) = 0 from lin_nfce), 'nfce 2.78: vendedora continua sem ler as notas');
reset role;
select pg_temp.erro2($$set role anon; select * from lin_vendas_com_nf(array[1::bigint])$$, 'permission', 'nfce 2.78: sem login não consulta');
reset role;
-- Linum 3.33: a vendedora reimprime a nota das próprias vendas (sem ler a tabela)
create temp table nf_dela as select (select id from lin_vendas where vendedora_id = '00000000-0000-0000-0000-00000000000c' and cancelada_em is null order by id desc limit 1) as venda,
  (select id from lin_vendas where vendedora_id <> '00000000-0000-0000-0000-00000000000c' and coalesce(criado_por, '00000000-0000-0000-0000-000000000000') <> '00000000-0000-0000-0000-00000000000c' order by id desc limit 1) as outra;
grant select on nf_dela to authenticated;
select pg_temp.ok((select venda is not null and outra is not null from nf_dela), 'nfce 3.33: preparo do teste (venda da vendedora e de outra pessoa)');
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.ok((select jsonb_array_length(lin_nfce_da_venda((select venda from nfce_ids))) >= 1
  and lin_nfce_da_venda((select venda from nfce_ids)) -> 0 ? 'xml' and not (lin_nfce_da_venda((select venda from nfce_ids)) -> 0 ? 'obs_interna')), 'nfce 3.33: a nota da venda sai com o XML e sem a observação interna');
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.ok((select jsonb_typeof(lin_nfce_da_venda((select venda from nf_dela))) = 'array'), 'nfce 3.33: vendedora lê as notas da própria venda');
select pg_temp.erro2($$select lin_nfce_da_venda((select outra from nf_dela))$$, 'suas vendas', 'nfce 3.33: vendedora não lê a nota da venda de outra');
select pg_temp.ok((select count(*) = 0 from lin_nfce), 'nfce 3.33: a tabela das notas continua fechada para a vendedora');
reset role;
select pg_temp.erro2($$set role anon; select lin_nfce_da_venda(1)$$, 'permission', 'nfce 3.33: sem login não lê');
reset role;
-- ======================================================== Linum 2.79: troca de presente e transferência de crédito
insert into lin_clientes (id, nome, telefone, criado_nome) values ('c0000000-0000-0000-0000-0000000000a1', 'Compradora Presente', '21900000001', 't'),
  ('c0000000-0000-0000-0000-0000000000a2', 'Ganhou Presente', '21900000002', 't');
insert into lin_trocas (loja_id, atendente_id, atendente_nome, cliente_id, venda_id, valor_devolvido, diferenca, devolucao_forma, criado_por)
select v.loja_id, '00000000-0000-0000-0000-00000000000c', 'Vendedora', 'c0000000-0000-0000-0000-0000000000a2', v.id, 100, -100, 'credito_loja', '00000000-0000-0000-0000-00000000000c'
from lin_vendas v where v.id = (select venda from nfce_ids);
create temp table pres as select max(id) as t from lin_trocas; grant select on pres to authenticated;
insert into lin_troca_itens (troca_id, tipo, variante_id, referencia, descricao, cor, tamanho, quantidade, valor_unitario, valor_total)
select (select t from pres), 'devolvida', i.variante_id, i.referencia, i.descricao, i.cor, i.tamanho, 1, 100, 100 from lin_venda_itens i where i.venda_id = (select venda from nfce_ids) limit 1;
insert into lin_creditos (cliente_id, tipo, valor, troca_id, observacao) values ('c0000000-0000-0000-0000-0000000000a2', 'devolucao', 100, (select t from pres), 'teste');
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000d');
select pg_temp.erro2($$select lin_troca_presente((select t from pres))$$, 'Só quem registrou', 'linum 2.79: outra pessoa não marca o presente');
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select lin_troca_presente((select t from pres));
select lin_troca_presente((select t from pres));
reset role;
select pg_temp.ok((select origem = 'Ganhou de presente' and situacao = 'possivel' and proximo_contato = (now() at time zone 'America/Sao_Paulo')::date + 7
   from lin_clientes where id = 'c0000000-0000-0000-0000-0000000000a2')
  and (select count(*) = 1 from lin_contatos where cliente_id = 'c0000000-0000-0000-0000-0000000000a2' and texto like '%ganhou de presente (troca T%')
  and (select count(*) = 1 from auditoria where acao = 'linum_troca_presente'),
  'linum 2.79: presente vira possível cliente com contato (uma vez só, mesmo chamando duas vezes) e auditoria');
-- transferência
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2($$select lin_credito_transferir('c0000000-0000-0000-0000-0000000000a2', 'c0000000-0000-0000-0000-0000000000a1', 10, 'teste de transf')$$, 'Somente o Dono', 'linum 2.79: só o Dono transfere crédito');
select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.erro2($$select lin_credito_transferir('c0000000-0000-0000-0000-0000000000a2', 'c0000000-0000-0000-0000-0000000000a1', 150, 'teste de transf')$$, 'tem só R$ 100,00', 'linum 2.79: não transfere mais que o saldo');
select pg_temp.erro2($$select lin_credito_transferir('c0000000-0000-0000-0000-0000000000a2', 'c0000000-0000-0000-0000-0000000000a2', 10, 'teste de transf')$$, 'outra pessoa', 'linum 2.79: não transfere para a mesma cliente');
select pg_temp.erro2($$select lin_credito_transferir('c0000000-0000-0000-0000-0000000000a2', 'c0000000-0000-0000-0000-0000000000a1', 10, 'x')$$, 'motivo', 'linum 2.79: transferência exige motivo');
select pg_temp.ok((select lin_credito_transferir('c0000000-0000-0000-0000-0000000000a2', 'c0000000-0000-0000-0000-0000000000a1', 60, 'presente trocado') = 60), 'linum 2.79: devolve o saldo de quem recebe');
select pg_temp.ok((select lin_credito_transferir('c0000000-0000-0000-0000-0000000000a2', 'c0000000-0000-0000-0000-0000000000a1', 40, 'resto do presente') = 100), 'linum 2.79: pode transferir em partes (o índice de operação não barra)');
reset role;
select pg_temp.ok(public.lin_cliente_saldo('c0000000-0000-0000-0000-0000000000a2') = 0 and public.lin_cliente_saldo('c0000000-0000-0000-0000-0000000000a1') = 100
  and (select count(*) = 4 from lin_creditos where tipo = 'transferencia') and (select count(*) = 2 from auditoria where acao = 'linum_credito_transferido'),
  'linum 2.79: saldos certos, extrato das duas e auditoria');
-- ======================================================== Linum 2.80: venda com crédito de troca não emite NFC-e
-- a1 (Compradora Presente) tem R$ 100 de crédito (2.79): venda de R$ 100 paga inteira com crédito e outra com parte
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
create temp table vcred as select lin_venda_registrar(jsonb_build_object('loja_id', (select loja_id from lin_vendas where id = (select venda from nfce_ids)),
  'cliente_id', 'c0000000-0000-0000-0000-0000000000a1',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', (select variante_id from lin_venda_itens where venda_id = (select venda from nfce_ids) limit 1), 'quantidade', 1, 'valor_unitario', 100)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito_loja', 'valor', 60), jsonb_build_object('forma', 'pix', 'valor', 40)))) as parte,
  null::bigint as inteira;
update vcred set inteira = lin_venda_registrar(jsonb_build_object('loja_id', (select loja_id from lin_vendas where id = (select venda from nfce_ids)),
  'cliente_id', 'c0000000-0000-0000-0000-0000000000a1',
  'itens', jsonb_build_array(jsonb_build_object('variante_id', (select variante_id from lin_venda_itens where venda_id = (select venda from nfce_ids) limit 1), 'quantidade', 1, 'valor_unitario', 40)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'credito_loja', 'valor', 40))));
reset role;
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select inteira from vcred), '')$$,
  'paga inteira com crédito', 'nfce 2.80: venda paga inteira com crédito de troca/devolução não emite nota');
select pg_temp.ok((select (j #>> '{venda,credito_usado}')::numeric = 60 and (j #>> '{venda,valor_total}')::numeric = 100
  from (select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select parte from vcred), '') j) x),
  'nfce 2.80: paga em parte com crédito: emite e a função recebe o crédito usado (vira desconto na nota)');
reset role;
-- ======================================================== Linum 2.94: dois emitentes (Ipanema padrão; Gávea MEI)
select pg_temp.ok((select count(*) = 0 from lin_nfce where emitente <> 1) and (select count(*) = 0 from lin_nfce_inut where emitente <> 1),
  'nfce 2.94: notas e inutilizações que já existiam ficam com a Linum Ipanema');
select pg_temp.ok((select nome = 'Linum Gávea (MEI)' and cnpj = '65353004000107' and crt = '4' and csosn = '102' and cfop = '5102' and serie = 1
  and ambiente = 2 and proximo_homolog = 1 from lin_nfce_config where id = 2), 'nfce 2.94: Gávea MEI criada (CRT 4, CSOSN 102, CFOP 5102, série 1, homologação)');
select pg_temp.ok((select nome = 'Linum Ipanema' from lin_nfce_config where id = 1), 'nfce 2.94: o emitente que existia vira Linum Ipanema');
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
create temp table v294 as select lin_venda_registrar(jsonb_build_object('loja_id', (select loja_id from lin_vendas where id = (select venda from nfce_ids)),
  'itens', jsonb_build_array(jsonb_build_object('variante_id', (select variante_id from lin_venda_itens where venda_id = (select venda from nfce_ids) limit 1), 'quantidade', 1, 'valor_unitario', 50)),
  'pagamentos', jsonb_build_array(jsonb_build_object('forma', 'pix', 'valor', 50)))) as venda;
reset role;
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from v294), '', '', '', 2::smallint)$$,
  'Complete os dados do emitente Linum Gávea', 'nfce 2.94: Gávea sem IE/endereço não reserva número');
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.erro2($$select lin_nfce_config_salvar('{"id":2,"cnpj":"46469501000112"}')$$, 'do outro emitente', 'nfce 2.94: CNPJ do outro emitente recusado');
select pg_temp.erro2($$select lin_nfce_config_salvar('{"id":2,"crt":"3"}')$$, 'CRT', 'nfce 2.94: CRT só 1 ou 4');
select lin_nfce_config_salvar('{"id":2,"ie":"99.999.999","razao":"RACHEL CORREIA DIENER SHOR","logradouro":"Rua da Gávea","numero":"1","bairro":"Gávea","cep":"22451-000"}');
select pg_temp.ok((select ie = '99999999' and crt = '4' from lin_nfce_config where id = 2) and (select ie = '12345678' from lin_nfce_config where id = 1),
  'nfce 2.94: Dono configura a Gávea sem mexer em Ipanema');
reset role;
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select parte from vcred), '', '', '', 2::smallint)$$,
  'tentativa de nota pela Linum Ipanema', 'nfce 2.94: venda com tentativa pendente de Ipanema não troca de emitente sem inutilizar');
create temp table p294 as select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda from v294), '', '', '', 2::smallint) as j;
select pg_temp.ok((select (j #>> '{nfce,emitente}')::int = 2 and (j #>> '{nfce,serie}')::int = 1 and (j #>> '{nfce,numero}')::int = 1
  and j #>> '{config,cnpj}' = '65353004000107' and j #>> '{config,crt}' = '4' from p294), 'nfce 2.94: nota pela Gávea com a numeração e o CNPJ dela');
select pg_temp.ok((select proximo_homolog = 2 from lin_nfce_config where id = 2), 'nfce 2.94: próximo número da Gávea sobe');
select pg_temp.ok((select (select tributos_aprox from lin_nfce_config where id = 1) and not (select tributos_aprox from lin_nfce_config where id = 2)),
  'nfce 2.95: Ipanema com tributos aproximados, Gávea (MEI) sem');
select pg_temp.ok((select j -> 'ibpt' = 'null'::jsonb and not exists (select 1 from jsonb_array_elements(j -> 'itens') x where x -> 'ibpt' <> 'null'::jsonb) from p294),
  'nfce 2.95: nota da Gávea sai sem os tributos aproximados (sem tabela do IBPT nem alíquotas)');
create temp table ip294 as select proximo_homolog as p from lin_nfce_config where id = 1;
select pg_temp.ok((select (_lin_nfce_ler('00000000-0000-0000-0000-00000000000b', (select (j #>> '{nfce,id}')::bigint from p294)) #>> '{config,cnpj}') = '65353004000107'),
  'nfce 2.94: cancelar/consultar usa o emitente da própria nota');
select pg_temp.ok((select (_lin_nfce_ler('00000000-0000-0000-0000-00000000000b', null) #>> '{config,cnpj}') = '46469501000112'),
  'nfce 2.94: sem nota e sem emitente = Ipanema');
select pg_temp.erro2($$select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', null, 1, 1, 1, 'Faixa da Gávea com nota dentro', 2::smallint)$$,
  'Há nota do sistema', 'nfce 2.94: inutilização por faixa olha as notas do emitente escolhido');
create temp table inut294 as select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000b', null, 1, 2, 2, 'Número pulado por engano na Gávea', 2::smallint) j;
select pg_temp.ok((select emitente = 2 from lin_nfce_inut where id = (select (j #>> '{inut,id}')::bigint from inut294))
  and (select proximo_homolog = 3 from lin_nfce_config where id = 2) and (select proximo_homolog = (select p from ip294) from lin_nfce_config where id = 1),
  'nfce 2.94: inutilização da Gávea reserva números só da Gávea');
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'linum_nfce_config' and detalhes ->> 'emitente' = '2'), 'nfce 2.94: auditoria da configuração com o emitente');
-- 2.98/2.99: o Estoque vê e imprime as notas; emitir, cancelar e inutilizar continuam do Dono
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000d', 999999999, '', '', '', 1::smallint)$$,
  'Somente o Dono emite', 'nfce 2.99: Estoque não emite nota');
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000c', 999999999, '', '', '', 1::smallint)$$,
  'Somente o Dono emite', 'nfce 2.98: vendedora continua sem emitir');
select pg_temp.erro2($$select _lin_nfce_ler('00000000-0000-0000-0000-00000000000d', null)$$, 'Somente o Dono', 'nfce 2.99: Estoque não consulta nem cancela pela função');
select pg_temp.ok((select (_lin_nfce_ler('00000000-0000-0000-0000-00000000000b', null) ->> 'dono') = 'true'), 'nfce 2.98: leitura diz à função se quem pede é o Dono');
select pg_temp.erro2($$select _lin_nfce_inut_preparar('00000000-0000-0000-0000-00000000000d', null, 1, 50, 50, 'Número pulado por engano no teste', 1::smallint)$$,
  'Somente o Dono inutiliza', 'nfce 2.98: Estoque não inutiliza número');
create temp table nfaut298 as select id from lin_nfce where situacao = 'autorizada' order by id limit 1;
insert into nfaut298 select id from lin_nfce where not exists (select 1 from nfaut298) order by id limit 1;
update lin_nfce set situacao = 'autorizada' where id = (select id from nfaut298) and situacao <> 'autorizada';
select pg_temp.erro2($$select _lin_nfce_gravar('00000000-0000-0000-0000-00000000000d', (select id from nfaut298), '{"situacao":"cancelada","protocolo":"1","motivo":"teste de cancelamento do estoque"}'::jsonb)$$,
  'Somente o Dono cancela', 'nfce 2.98: Estoque não cancela (segunda trava no banco)');
-- 3.0: venda com nota válida em produção não emite mais nada (nem teste) até cancelar
update lin_nfce set ambiente = 1 where id = (select id from nfaut298);
select pg_temp.erro2($$select _lin_nfce_preparar('00000000-0000-0000-0000-00000000000b', (select venda_id from lin_nfce where id = (select id from nfaut298)), '', '', '', 1::smallint)$$,
  'já tem NFC-e válida (produção)', 'nfce 3.0: venda com nota em produção não emite nem nota de teste');
update lin_nfce set ambiente = 2 where id = (select id from nfaut298);
-- 3.1: perfil da cliente (todas as compras para quem vende, sem valores; valor e formas só para o Dono)
create temp table pf31 as select v.cliente_id c, count(*) n from lin_vendas v where v.cliente_id is not null and v.cancelada_em is null
  group by 1 having bool_or(v.vendedora_id <> '00000000-0000-0000-0000-00000000000c') order by 2 desc limit 1;
grant select on pf31 to authenticated;
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000b');
select pg_temp.ok((select jsonb_array_length(r -> 'compras') = (select n from pf31) and (r -> 'compras' -> 0 ->> 'valor') is not null and (r ->> 'dono')::boolean
  and jsonb_array_length(r -> 'compras' -> 0 -> 'itens') > 0 from (select lin_cliente_perfil((select c from pf31)) r) x), 'perfil 3.1: Dono vê todas as compras com valor');
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.ok((select jsonb_array_length(r -> 'compras') = (select n from pf31) and (r -> 'compras' -> 0 -> 'valor') = 'null'::jsonb
  and (r -> 'compras' -> 0 -> 'formas') = 'null'::jsonb and not (r ->> 'dono')::boolean from (select lin_cliente_perfil((select c from pf31)) r) x),
  'perfil 3.1: vendedora vê todas as compras da cliente (inclusive de outras vendedoras), sem valor nem forma de pagamento');
select pg_temp.erro2($$select lin_cliente_perfil(gen_random_uuid())$$, 'Cliente não encontrada', 'perfil 3.1: cliente inexistente');
select pg_temp.como('00000000-0000-0000-0000-0000000a0001');
select pg_temp.erro2($$select lin_cliente_perfil((select c from pf31))$$, 'Sem acesso ao Sistema Linum', 'perfil 3.1: login sem papel no Linum não lê o perfil');
reset role;
grant select on nfaut298, v294 to authenticated;
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000d');
select pg_temp.ok((select count(*) > 0 from lin_nfce) and (select count(*) = 2 from lin_nfce_config), 'nfce 2.98: Estoque vê todas as notas e os emitentes');
select pg_temp.ok((select count(*) = 0 from lin_nfce_inut), 'nfce 2.98: Estoque não vê as inutilizações');
select pg_temp.ok((select r -> 'venda' ? 'valor_total' and not (r -> 'venda' ? 'comissao_valor') and not (r -> 'venda' ? 'comissao_pct')
  and jsonb_array_length(r -> 'itens') > 0 from (select lin_nfce_venda((select venda from v294)) r) x), 'nfce 2.98: resumo da venda para a nota, sem comissão');
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2($$select lin_nfce_venda((select venda from v294))$$, 'Somente o Dono ou o Estoque', 'nfce 2.98: vendedora não lê o resumo de outra venda');
select pg_temp.ok((select count(*) = 0 from lin_nfce), 'nfce 2.98: vendedora continua sem ver as notas');
reset role;
reset role;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- Buscador 1.11 / Painel 1.3: leves (totais no servidor)
reset role;
reset request.jwt.claim.sub;
insert into nf_empresas (cnpj, nome) values ('88888888000188', 'Leve Ltda');
insert into nf_acessos values ('00000000-0000-0000-0000-0000000a0001', '88888888000188');
insert into nf_notas (cnpj_consulta, tipo, chave, emit_cnpj, emit_nome, dest_cnpj, dest_nome, data_emissao, valor, situacao, papel, completo) values
  ('88888888000188', 'NFE',  'LV1', '55555555000155', 'Fornecedor A', '88888888000188', 'Leve Ltda', '2026-10-05 12:00-03', 100, 'Autorizada', 'recebida', false),
  ('88888888000188', 'NFE',  'LV2', '55555555000155', 'Fornecedor A', '88888888000188', 'Leve Ltda', '2026-11-01 01:00-03', 50,  'Autorizada', 'recebida', true),
  ('88888888000188', 'NFSE', 'LV3', '66666666000166', 'Fornecedor B', '88888888000188', 'Leve Ltda', '2026-11-10 12:00-03', 30,  'Cancelada',  'recebida', true),
  ('88888888000188', 'NFSE', 'LV4', '88888888000188', 'Aviso Ltda', null, 'Cliente sem doc', '2026-11-12 12:00-03', 70, 'Autorizada', 'emitida', true),
  ('77777777000178', 'NFE',  'LV5', '55555555000155', 'Fornecedor A', '77777777000178', 'Aviso Longe', '2026-11-12 12:00-03', 999, 'Autorizada', 'recebida', true);
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000a0001');
select pg_temp.ok((select jsonb_array_length(nf_painel_totais('88888888000188') -> 'grupos') = 3), 'leve: painel devolve grupos mês × tipo × papel × outra parte (sem a cancelada)');
select pg_temp.ok((select g -> 0 = '"2026-11"' and (g ->> 6)::numeric = 50 from jsonb_array_elements(nf_painel_totais('88888888000188') -> 'grupos') g where g ->> 2 = 'recebida' and g ->> 0 = '2026-11'),
  'leve: o mês é o de Brasília (01/11 01h de Brasília = novembro)');
select pg_temp.ok((select jsonb_array_length(nf_painel_totais('88888888000188', p_canceladas => true) -> 'grupos') = 4), 'leve: com canceladas entra a cancelada');
select pg_temp.ok((select jsonb_array_length(nf_painel_totais('88888888000188', '2026-11-01', '2026-11-30') -> 'grupos') = 2)
  and (select jsonb_array_length(nf_painel_totais('88888888000188', p_mes => 10) -> 'grupos') = 1)
  and (select jsonb_array_length(nf_painel_totais('88888888000188', p_tipo => 'NFE') -> 'grupos') = 2), 'leve: período, mês de todos os anos e tipo filtram no servidor');
select pg_temp.ok((select nf_painel_totais('88888888000188') -> 'anos' = '[2026]'::jsonb), 'leve: anos com nota da empresa');
select pg_temp.ok((select (g ->> 3) is null and g ->> 4 = 'Cliente sem doc' from jsonb_array_elements(nf_painel_totais('88888888000188') -> 'grupos') g where g ->> 2 = 'emitida'), 'leve: venda agrupa pelo cliente');
select pg_temp.erro2($$select nf_painel_totais('77777777000178')$$, 'Sem acesso a esta empresa', 'leve: painel recusa empresa que o login não vê');
select pg_temp.erro2($$select * from nf_painel_notas('77777777000178', 'recebida')$$, 'Sem acesso a esta empresa', 'leve: notas recusam empresa que o login não vê');
select pg_temp.ok((select count(*) = 2 from nf_painel_notas('88888888000188', 'recebida')) and (select count(*) = 1 from nf_painel_notas('88888888000188', 'recebida', p_limite => 1))
  and (select chave = 'LV1' from nf_painel_notas('88888888000188', 'recebida', p_limite => 1, p_desde => 1)), 'leve: notas do filtro em páginas, mais recentes primeiro');
select pg_temp.ok((select count(*) = 1 from nf_painel_notas('88888888000188', 'emitida', p_parte => 'Cliente sem doc'))
  and (select count(*) = 0 from nf_painel_notas('88888888000188', 'recebida', p_parte => '66666666000166'))
  and (select count(*) = 1 from nf_painel_notas('88888888000188', 'recebida', p_parte => '66666666000166', p_canceladas => true)), 'leve: filtro por fornecedor/cliente (documento ou nome)');
select pg_temp.ok((select r ->> 'notas' = '3' and (r ->> 'total')::numeric = 150 and r ->> 'pendentes' = '1' from nf_buscador_resumo('88888888000188', p_papel => 'recebida') r),
  'leve: resumo do Buscador (notas, total sem canceladas, NF-e só resumo)');
select pg_temp.ok((select nf_buscador_resumo('88888888000188', p_q => 'fornecedor b') ->> 'notas' = '1')
  and (select nf_buscador_resumo('88888888000188', p_de => '2026-11-01', p_ate => '2026-11-01') ->> 'notas' = '1'), 'leve: resumo com busca por texto e De/Até de Brasília');
select pg_temp.erro2($$select nf_buscador_resumo('77777777000178')$$, 'Sem acesso a esta empresa', 'leve: resumo recusa empresa que o login não vê');
select pg_temp.erro2($$select nf_guardar_emitidas('88888888000188', false)$$, 'Somente a equipe Nervia', 'leve: cliente não muda "Guardar NFS-e emitidas"');
select pg_temp.erro2($$update nf_empresas set guardar_nfse_emitidas = false where cnpj = '88888888000188'$$, 'permission denied', 'leve: a tela não grava a coluna direto');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select pg_temp.ok((select nf_painel_totais('77777777000178') -> 'grupos' ->> 0 is not null), 'leve: equipe Nervia vê qualquer empresa');
select nf_guardar_emitidas('88888888000188', false);
select nf_guardar_emitidas('88888888000188', false);
reset role;
select pg_temp.ok((select not guardar_nfse_emitidas from nf_empresas where cnpj = '88888888000188')
  and (select count(*) = 1 from auditoria where acao = 'nf_guardar_emitidas_alterado' and cnpj = '88888888000188' and detalhes = '{"antes": true, "depois": false}'::jsonb),
  'leve: equipe Nervia desliga "Guardar NFS-e emitidas", com auditoria (sem repetir quando nada muda)');
select pg_temp.ok((select bool_and(guardar_nfse_emitidas) from nf_empresas where cnpj <> '88888888000188'), 'leve: as outras empresas continuam guardando (padrão sim)');
do $$ begin
  set local role anon;
  perform nf_painel_totais('88888888000188');
  raise exception 'devia recusar';
exception when insufficient_privilege then null;
end $$;
select pg_temp.ok(true, 'leve: sem login não chama os totais');
reset role;
reset request.jwt.claim.sub;

-- ======================================================== Corrida contra o relógio (cor_)
reset role;
select jsonb_agg(jsonb_build_array(round(2009.1 * i / 370, 2), 0.5)) as gh37 from generate_series(0, 370) i \gset
select jsonb_agg(jsonb_build_array(round(2009.1 * i / 400, 2), -1)) as gh40 from generate_series(0, 400) i \gset
select jsonb_agg(jsonb_build_array(round(1500 * i / 370, 2), 0)) as ghcurto from generate_series(0, 370) i \gset
select jsonb_agg(jsonb_build_array(case when i = 200 then 1500 else round(2009.1 * i / 370, 2) end, 0)) as ghpulo from generate_series(0, 370) i \gset
set role anon;
select (public.cor_jogador_criar('Piloto Um', '{"n":"Aurora","num":7,"skin":"#AABBCC","x":"<script>","vel":80}'::jsonb, 'senha-um')) ->> 'token' as t1 \gset
select (public.cor_jogador_criar('Piloto Dois', '{}', 'senha-dois')) ->> 'token' as t2 \gset
select (public.cor_jogador_criar('Piloto Tres', '{}', 'senha-tres')) ->> 'token' as t3 \gset
select pg_temp.ok(length(:'t1') = 64 and :'t1' ~ '^[0-9a-f]+$', 'corrida: jogador criado pelo anon recebe um token');
select pg_temp.erro2($$select public.cor_jogador_criar('piloto um', '{}', 'abcd')$$, 'já está em uso', 'corrida: apelido repetido (sem diferença de maiúsculas) recusado');
select pg_temp.erro2($$select public.cor_jogador_criar('ab', '{}', 'abcd')$$, 'de 3 a 18', 'corrida: apelido curto recusado');
select pg_temp.erro2($$select public.cor_jogador_criar('<b>oi</b>', '{}', 'abcd')$$, 'Use só letras', 'corrida: apelido com caracteres estranhos recusado');
select pg_temp.erro2($$select id from public.cor_jogadores$$, 'permission denied', 'corrida: tela não lê as tabelas cor_ direto');
select pg_temp.erro2($$select public._cor_hash('x')$$, 'permission denied', 'corrida: funções auxiliares fechadas para a tela');
select pg_temp.erro2($$select public.cor_jogador('00')$$, 'não encontrado', 'corrida: token inválido recusado');
select pg_temp.ok((public.cor_jogador(:'t1')) ->> 'apelido' = 'Piloto Um', 'corrida: token encontra o jogador');
select pg_temp.ok((public.cor_enviar(:'t1', jsonb_build_object('pista','serra-azul','disp','pc','voltas',jsonb_build_array(38.2,37.05,37.4),
  'validas',jsonb_build_array(true,true,true),'setores',jsonb_build_array(11.6,12.4,13.05),'fantasma',:'gh37'::jsonb,
  'piloto','{"n":"Aurora","num":7}'::jsonb))) -> 'posicoes' -> 'pc' -> 'geral' ->> 'pos' = '1', 'corrida: corrida válida gravada, 1º no ranking');
select pg_temp.erro2(format($$select public.cor_enviar(%L, '{"pista":"serra-azul","disp":"pc","voltas":[40,40,40],"validas":[false,false,false]}')$$, :'t1'),
  'Espere um pouco', 'corrida: limite de um envio a cada 45 s');
select pg_temp.erro2(format($$select public.cor_enviar(%L, jsonb_build_object('pista','serra-azul','disp','pc','voltas','[20,40,40]'::jsonb,'validas','[true,true,true]'::jsonb))$$, :'t2'),
  'impossível', 'corrida: volta abaixo do possível recusada');
select pg_temp.erro2(format($$select public.cor_enviar(%L, jsonb_build_object('pista','serra-azul','disp','pc','voltas','[37,40,40]'::jsonb,'validas','[true,false,false]'::jsonb,'setores','[10,10,10]'::jsonb,'fantasma',%L::jsonb))$$, :'t2', :'gh37'),
  'setores não batem', 'corrida: setores que não somam a volta recusados');
select pg_temp.erro2(format($$select public.cor_enviar(%L, jsonb_build_object('pista','serra-azul','disp','pc','voltas','[37,40,40]'::jsonb,'validas','[true,false,false]'::jsonb,'setores','[12,12,13]'::jsonb,'fantasma',%L::jsonb))$$, :'t2', :'gh40'),
  'não confere com o tempo', 'corrida: trajeto com número de pontos diferente do tempo recusado');
select pg_temp.erro2(format($$select public.cor_enviar(%L, jsonb_build_object('pista','serra-azul','disp','pc','voltas','[37,40,40]'::jsonb,'validas','[true,false,false]'::jsonb,'setores','[12,12,13]'::jsonb,'fantasma',%L::jsonb))$$, :'t2', :'ghcurto'),
  'não completa', 'corrida: trajeto que não completa a volta recusado');
select pg_temp.erro2(format($$select public.cor_enviar(%L, jsonb_build_object('pista','serra-azul','disp','pc','voltas','[37,40,40]'::jsonb,'validas','[true,false,false]'::jsonb,'setores','[12,12,13]'::jsonb,'fantasma',%L::jsonb))$$, :'t2', :'ghpulo'),
  'pula um trecho', 'corrida: trajeto que corta caminho recusado');
select pg_temp.erro2(format($$select public.cor_enviar(%L, '{"pista":"outra","disp":"pc","voltas":[40,40,40],"validas":[false,false,false]}')$$, :'t2'), 'Pista desconhecida', 'corrida: pista desconhecida recusada');
-- jogador 2: corrida com uma volta válida (sem total) no celular; jogador 3 no computador mais lento
select pg_temp.ok((public.cor_enviar(:'t2', jsonb_build_object('pista','serra-azul','disp','cel','voltas','[40,40.5,41]'::jsonb,'validas','[true,false,false]'::jsonb,
  'setores','[13,13,14]'::jsonb,'fantasma',:'gh40'::jsonb))) ->> 'total' is null, 'corrida: com volta inválida não há tempo total');
select pg_temp.ok((public.cor_enviar(:'t3', jsonb_build_object('pista','serra-azul','disp','pc','voltas','[40,40.5,41]'::jsonb,'validas','[true,true,true]'::jsonb,
  'setores','[13,13,14]'::jsonb,'fantasma',:'gh40'::jsonb))) -> 'posicoes' -> 'pc' -> 'geral' = '{"pos":2,"de":2}', 'corrida: posição 2 de 2 no computador');
reset role;
select pg_temp.ok((select c.piloto = '{"n":"Aurora","num":7,"skin":"#aabbcc","vel":70,"cur":70,"lar":70}'::jsonb from cor_corridas c join cor_jogadores j on j.id = c.jogador_id where j.apelido = 'Piloto Um')
  and (select piloto from cor_jogadores where apelido = 'Piloto Um') = '{"n":"Aurora","num":7,"skin":"#aabbcc"}'::jsonb,
  'corrida: carta só com campos conhecidos; atributos do nível, não os do navegador');
select pg_temp.ok((select piloto from cor_jogadores where apelido = 'Piloto Dois') = '{}'::jsonb, 'corrida: carta vazia aceita');
select pg_temp.ok((select xp from cor_jogadores where apelido = 'Piloto Um') = 100 and (select corridas from cor_jogadores where apelido = 'Piloto Um') = 1,
  'card: corrida com volta válida e recorde pessoal dá 100 de experiência');
update cor_jogadores set ultimo_envio = null;
set role anon;
-- corrida pior não troca o fantasma; melhor troca
select pg_temp.ok((public.cor_enviar(:'t1', jsonb_build_object('pista','serra-azul','disp','pc','voltas','[40,40.5,41]'::jsonb,'validas','[true,true,true]'::jsonb,
  'setores','[13,13,14]'::jsonb,'fantasma',:'gh40'::jsonb))) ->> 'recorde_pessoal' = 'false', 'corrida: volta pior não troca o fantasma');
select pg_temp.ok(((select public.cor_ranking('serra-azul', 'pc')) -> 'linhas' -> 0 ->> 'tempo')::numeric = 37.05
  and jsonb_array_length((select public.cor_ranking('serra-azul', 'pc')) -> 'linhas') = 2, 'corrida: ranking vale o melhor tempo de cada um');
select pg_temp.ok(((select public.cor_ranking('serra-azul', 'pc', 'total')) -> 'linhas' -> 0 ->> 'tempo')::numeric = 112.65, 'corrida: ranking de 3 voltas');
select pg_temp.ok(jsonb_array_length((select public.cor_ranking('serra-azul', 'cel')) -> 'linhas') = 1
  and jsonb_array_length((select public.cor_ranking('serra-azul', 'cel', 'total')) -> 'linhas') = 0, 'corrida: celular e computador em rankings separados');
select pg_temp.ok(((select public.cor_ranking('serra-azul', 'pc', 'volta', 'dia', null, :'t3')) -> 'linhas' -> 1 ->> 'eu') = 'true', 'corrida: ranking marca a minha linha');
select pg_temp.ok((public.cor_fantasma(((select public.cor_ranking('serra-azul', 'pc')) -> 'linhas' -> 0 ->> 'id')::uuid, 'serra-azul', 'pc')) ->> 'volta' = '37.050'
  and jsonb_array_length((public.cor_fantasma(((select public.cor_ranking('serra-azul', 'pc')) -> 'linhas' -> 0 ->> 'id')::uuid, 'serra-azul', 'pc')) -> 'pontos') = 371,
  'corrida: fantasma do 1º colocado disponível');
-- grupos com senha
select (public.cor_grupo_criar(:'t1', 'Amigos  da Pista', 'segredo1')) ->> 'codigo' as g1 \gset
select pg_temp.ok(:'g1' ~ '^TL-[A-Z2-9]{4}$', 'corrida: grupo criado com código');
select pg_temp.erro2(format($$select public.cor_grupo_criar(%L, 'amigos da pista', 'outra1')$$, :'t2'), 'Já existe', 'corrida: nome de grupo repetido recusado');
select pg_temp.erro2(format($$select public.cor_grupo_criar(%L, 'Turma X', '12')$$, :'t2'), 'de 4 a 40', 'corrida: senha curta recusada');
select pg_temp.erro2(format($$select public.cor_ranking('serra-azul', 'pc', 'volta', 'tudo', %L, %L)$$, :'g1', :'t3'), 'não está nesse grupo', 'corrida: ranking do grupo só para quem é do grupo');
select pg_temp.ok((public.cor_grupo_entrar(:'t3', :'g1', 'errada')) ->> 'erro' = 'Senha errada.', 'corrida: senha errada não entra');
select pg_temp.ok((public.cor_grupo_entrar(:'t3', 'TL-ZZZZ', 'x')) ->> 'erro' like 'Não existe%', 'corrida: código inexistente');
select pg_temp.ok((public.cor_grupo_entrar(:'t3', lower(:'g1'), 'segredo1')) ->> 'ok' = 'true', 'corrida: entra com a senha certa (código sem diferença de maiúsculas)');
select pg_temp.ok(jsonb_array_length((select public.cor_ranking('serra-azul', 'pc', 'volta', 'tudo', :'g1', :'t3')) -> 'linhas') = 2, 'corrida: ranking do grupo com os membros');
select pg_temp.ok((public.cor_posicoes(:'t3', 'serra-azul')) -> 'pc' -> 'grupos' -> 0 -> 'posicao' = '{"pos":2,"de":2}'
  and (public.cor_meus_grupos(:'t3')) -> 0 ->> 'membros' = '2', 'corrida: posição no geral e no grupo');
select public.cor_grupo_entrar(:'t2', :'g1', 'e1'), public.cor_grupo_entrar(:'t2', :'g1', 'e2'), public.cor_grupo_entrar(:'t2', :'g1', 'e3'),
       public.cor_grupo_entrar(:'t2', :'g1', 'e4'), public.cor_grupo_entrar(:'t2', :'g1', 'e5');
select pg_temp.erro2(format($$select public.cor_grupo_entrar(%L, %L, 'segredo1')$$, :'t2', :'g1'), 'Muitas tentativas', 'corrida: 5 senhas erradas bloqueiam por 15 min');
select public.cor_grupo_sair(:'t3', :'g1');
select pg_temp.ok((public.cor_meus_grupos(:'t3')) = '[]'::jsonb, 'corrida: sair do grupo');
select public.cor_jogador_apelido(:'t3', 'Piloto Três');
select pg_temp.ok((public.cor_jogador(:'t3')) ->> 'apelido' = 'Piloto Três', 'corrida: trocar o apelido (com acento)');
reset role;
select pg_temp.ok((select count(*) = 0 from cor_sessoes where token_hash = :'t1') and (select count(*) = 1 from cor_sessoes where token_hash = encode(sha256(convert_to(:'t1', 'UTF8')), 'hex')),
  'corrida: só o hash do token fica no banco');
select pg_temp.ok((select count(*) from cor_grupos where senha_hash like '%segredo1%') = 0, 'corrida: senha do grupo guardada só em hash');
-- ---------------------------------------------------- "meu card": senha, outro aparelho, evolução no servidor
select pg_temp.ok((select senha_hash is not null and senha_hash !~ 'senha-um' from cor_jogadores where apelido = 'Piloto Um'), 'card: senha guardada só em hash');
set role anon;
select pg_temp.erro2($$select public.cor_jogador_criar('Piloto Cinco', '{}', '123')$$, 'de 4 a 60', 'card: senha curta recusada');
select pg_temp.erro2($$select public.cor_jogador_criar('Piloto Cinco', '{}', null)$$, 'de 4 a 60', 'card: card sem senha recusado');
select pg_temp.ok((public.cor_entrar('piloto um', 'errada')) ->> 'erro' = 'Apelido ou senha errados.', 'card: senha errada não entra');
select pg_temp.ok((public.cor_entrar('Ninguém Aqui', 'x1234')) ->> 'erro' = 'Apelido ou senha errados.', 'card: apelido inexistente, mesma mensagem');
select (public.cor_entrar(' PILOTO  UM ', 'senha-um')) ->> 'token' as t1b \gset
select pg_temp.ok(length(:'t1b') = 64 and :'t1b' <> :'t1', 'card: entrar em outro aparelho com apelido e senha dá um token novo');
select pg_temp.ok((public.cor_jogador(:'t1b')) ->> 'apelido' = 'Piloto Um' and (public.cor_jogador(:'t1')) ->> 'apelido' = 'Piloto Um',
  'card: os dois aparelhos entram no mesmo card');
select pg_temp.ok((public.cor_jogador(:'t1b')) -> 'carta' ->> 'vel' = '70' and (public.cor_jogador(:'t1b')) ->> 'tem_senha' = 'true'
  and ((public.cor_jogador(:'t1b')) ->> 'xp')::int > 0, 'card: o outro aparelho vê a mesma evolução (vem do servidor)');
select public.cor_entrar('Piloto Dois', 'e1'), public.cor_entrar('Piloto Dois', 'e2'), public.cor_entrar('Piloto Dois', 'e3'),
       public.cor_entrar('Piloto Dois', 'e4'), public.cor_entrar('Piloto Dois', 'e5');
select pg_temp.ok((public.cor_entrar('Piloto Dois', 'senha-dois')) ->> 'erro' like 'Muitas tentativas%', 'card: 5 senhas erradas bloqueiam por 15 min');
-- aparência: atributos mandados pelo navegador são ignorados
select pg_temp.ok((public.cor_carta_salvar(:'t1b', '{"n":"Aurora Nova","num":9,"vel":100,"cur":100}')) -> 'carta' = '{"n":"Aurora Nova","num":9,"vel":70,"cur":70,"lar":70}'::jsonb,
  'card: trocar a aparência não mexe nos atributos');
reset role;
-- subir de nível: atributos sobem iguais para todos
update cor_jogadores set xp = 290, ultimo_envio = null where apelido = 'Piloto Três';
set role anon;
select public.cor_enviar(:'t3', jsonb_build_object('pista','serra-azul','disp','pc','voltas','[40,40.5,41]'::jsonb,'validas','[true,true,true]'::jsonb,
  'setores','[13,13,14]'::jsonb,'fantasma',:'gh40'::jsonb,'piloto','{"vel":100,"cur":100,"lar":100}'::jsonb)) as r3 \gset
select pg_temp.ok((:'r3'::jsonb) ->> 'subiu' = 'true' and (:'r3'::jsonb) -> 'eu' ->> 'nivel' = '2' and (:'r3'::jsonb) -> 'eu' ->> 'xp' = '50'
  and (:'r3'::jsonb) ->> 'xp_ganho' = '60' and (:'r3'::jsonb) -> 'eu' -> 'carta' ->> 'vel' = '72', 'card: 300 de experiência = sobe de nível e os atributos sobem');
reset role;
select pg_temp.ok((select c.piloto ->> 'vel' from cor_corridas c join cor_jogadores j on j.id = c.jogador_id where j.apelido = 'Piloto Três' order by c.id desc limit 1) = '70',
  'card: a corrida grava a carta do servidor, não a do navegador');
-- card antigo (sem senha) cria a senha no aparelho dele; trocar a senha tira os outros aparelhos
update cor_jogadores set senha_hash = null, senha_sal = null where apelido = 'Piloto Três';
set role anon;
select pg_temp.ok((public.cor_entrar('Piloto Três', 'senha-tres')) ->> 'erro' like '%ainda não tem senha%', 'card: card antigo sem senha avisa como criar');
select pg_temp.ok((public.cor_jogador(:'t3')) ->> 'tem_senha' = 'false', 'card: card antigo aparece sem senha');
select pg_temp.ok((public.cor_senha(:'t3', 'nova-tres')) ->> 'ok' = 'true', 'card: card antigo cria a senha sem pedir a atual');
select (public.cor_entrar('Piloto Três', 'nova-tres')) ->> 'token' as t3b \gset
select pg_temp.ok(length(:'t3b') = 64, 'card: depois de criar a senha entra em outro aparelho');
select pg_temp.ok((public.cor_senha(:'t3', 'outra-tres', 'errada')) ->> 'erro' = 'A senha atual está errada.', 'card: trocar a senha exige a atual');
select pg_temp.ok((public.cor_senha(:'t3', 'outra-tres', 'nova-tres')) ->> 'ok' = 'true', 'card: trocar a senha com a atual');
select pg_temp.erro2(format($$select public.cor_jogador(%L)$$, :'t3b'), 'não encontrado', 'card: trocar a senha tira os outros aparelhos');
select pg_temp.ok((public.cor_jogador(:'t3')) ->> 'apelido' = 'Piloto Três', 'card: o aparelho que trocou a senha continua');
select public.cor_sair(:'t1b');
select pg_temp.erro2(format($$select public.cor_jogador(%L)$$, :'t1b'), 'não encontrado', 'card: sair do card neste aparelho');
select pg_temp.ok((public.cor_jogador(:'t1')) ->> 'apelido' = 'Piloto Um', 'card: sair num aparelho não tira os outros');
select pg_temp.erro2($$select public._cor_senha('a', 'b')$$, 'permission denied', 'card: funções auxiliares do card fechadas para a tela');
select pg_temp.erro2($$select token_hash from public.cor_sessoes$$, 'permission denied', 'card: tela não lê as sessões');
reset role;
-- TurboLiga admin (20261203000300): senha de grupo à vista para quem criou e para o admin; admin troca senha de card
select (public.cor_grupo_criar(:'t1', 'Turma Nova', 'abc123')) ->> 'codigo' as g2 \gset
select pg_temp.ok((select senha_texto = 'abc123' from cor_grupos where codigo = :'g2'), 'admin: grupo novo guarda a senha em texto');
update cor_grupos set senha_texto = null where codigo = :'g1';
update cor_jogadores set admin = true where apelido = 'Piloto Dois';
set role anon;
select pg_temp.ok((select e ->> 'senha' = 'abc123' and (e ->> 'pode_senha')::bool from jsonb_array_elements(public.cor_meus_grupos(:'t1')) e where e ->> 'codigo' = :'g2'),
  'admin: quem criou vê a senha do grupo');
select pg_temp.ok((public.cor_jogador(:'t2')) ->> 'admin' = 'true' and (public.cor_jogador(:'t3')) ->> 'admin' = 'false', 'admin: o card diz se é administrador');
select pg_temp.erro2(format($$select public.cor_admin_lista(%L)$$, :'t3'), 'Somente o card administrador', 'admin: card comum não abre a administração');
select pg_temp.ok((select e ->> 'senha' = 'abc123' from jsonb_array_elements((public.cor_admin_lista(:'t2')) -> 'grupos') e where e ->> 'codigo' = :'g2'),
  'admin: administrador vê a senha de todos os grupos');
select pg_temp.ok((select e ->> 'senha' is null from jsonb_array_elements((public.cor_admin_lista(:'t2')) -> 'grupos') e where e ->> 'codigo' = :'g1'),
  'admin: grupo antigo aparece sem senha (não dá para recuperar)');
select pg_temp.ok(not ((public.cor_admin_lista(:'t2')) -> 'cards')::text ~ 'senha_hash|senha-', 'admin: lista de cards não traz senha');
select pg_temp.erro2(format($$select public.cor_grupo_senha(%L, %L, 'nova99')$$, :'t3', :'g2'), 'Só quem criou', 'admin: card comum não troca a senha do grupo dos outros');
select pg_temp.ok((public.cor_grupo_senha(:'t2', :'g1', 'nova99')) ->> 'senha' = 'nova99', 'admin: administrador define nova senha do grupo antigo');
select pg_temp.ok((public.cor_grupo_entrar(:'t3', :'g1', 'nova99')) ->> 'ok' = 'true', 'admin: entra no grupo com a senha nova');
select pg_temp.ok((public.cor_grupo_senha(:'t1', :'g2', 'outra77')) ->> 'senha' = 'outra77', 'admin: quem criou troca a senha do grupo');
select pg_temp.erro2(format($$select public.cor_admin_card_senha(%L, 'Piloto Um', 'nova-um')$$, :'t3'), 'Somente o card administrador', 'admin: card comum não troca senha de card');
select pg_temp.ok((public.cor_admin_card_senha(:'t2', 'piloto um', 'nova-um')) ->> 'apelido' = 'Piloto Um', 'admin: administrador define nova senha de card');
select pg_temp.erro2(format($$select public.cor_jogador(%L)$$, :'t1'), 'não encontrado', 'admin: nova senha tira o card dos aparelhos');
select pg_temp.ok((public.cor_entrar('Piloto Um', 'nova-um')) ->> 'ok' = 'true', 'admin: dono entra com a senha nova');
select pg_temp.erro2($$select public._cor_admin('x')$$, 'permission denied', 'admin: funções auxiliares fechadas para a tela');
reset role;
select pg_temp.ok((select count(*) = 2 from auditoria where acao in ('corrida_grupo_senha_admin', 'corrida_card_senha_admin') and detalhes::text !~ 'nova'),
  'admin: ações do administrador na auditoria, sem a senha');
select pg_temp.ok(position('d - d0 > 9 then' in pg_get_functiondef('public.cor_enviar(text,jsonb)'::regprocedure)) > 0
  and position('7.6' in pg_get_functiondef('public.cor_enviar(text,jsonb)'::regprocedure)) = 0,
  'trajetória: conferência do trajeto aceita até 9 m por amostra (caminho por dentro da curva)');
-- ---------------------------------------------------------------- Linum 3.9: importar NF-e de compra
reset role;
reset request.jwt.claim.sub;
create temp table nfc_x (k text primary key, v text);
grant all on nfc_x to authenticated;
insert into nfc_x values ('xml', '<?xml version="1.0" encoding="UTF-8"?><nfeProc xmlns="http://www.portalfiscal.inf.br/nfe" versao="4.00"><NFe><infNFe Id="NFe33261299888777000166550010000123451000012345" versao="4.00">'
  || '<ide><nNF>12345</nNF><dhEmi>2026-12-10T10:00:00-03:00</dhEmi></ide><emit><CNPJ>99888777000166</CNPJ><xNome>BIJU TESTE LTDA</xNome></emit><dest><CNPJ>46469501000112</CNPJ></dest>'
  || '<det nItem="1"><prod><cProd>CO9001</cProd><xProd>COLAR TESTE DOURADO</xProd><NCM>71171900</NCM><uCom>UN</uCom><qCom>3.0000</qCom><vProd>300.00</vProd><vFrete>15.00</vFrete><vDesc>6.00</vDesc></prod><imposto><IPI><IPITrib><vIPI>3.00</vIPI></IPITrib></IPI></imposto></det>'
  || '<det nItem="2"><prod><cProd>CO9002</cProd><xProd>BRINCO TESTE</xProd><NCM>71171900</NCM><uCom>UN</uCom><qCom>2.0000</qCom><vProd>100.00</vProd></prod><imposto><ICMS><ICMSSN202><vICMSST>4.00</vICMSST></ICMSSN202></ICMS></imposto></det>'
  || '<det nItem="3"><prod><cProd>EMB</cProd><xProd>EMBALAGEM</xProd><NCM>48191000</NCM><uCom>KG</uCom><qCom>0.5000</qCom><vProd>10.00</vProd></prod></det>'
  || '<total><ICMSTot><vNF>426.00</vNF></ICMSTot></total></infNFe></NFe></nfeProc>');
insert into nfc_x values ('xml_outro', replace((select v from nfc_x where k = 'xml'), '46469501000112', '11222333000181'));
insert into nfc_x values ('xml2', replace(replace((select v from nfc_x where k = 'xml'), '0000123451000012345', '0000123461000012346'), '<nNF>12345', '<nNF>12346'));
insert into nfc_x select 'gav', id::text from lin_lojas where nome = 'Gávea';
insert into nfc_x select 'ipa', id::text from lin_lojas where nome = 'Ipanema';
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000c');   -- vendedora
select pg_temp.erro2($$select lin_nfe_compra_previa((select v from nfc_x where k = 'xml'))$$, 'Somente o Dono ou o Estoque', 'linum 3.9: vendedora não importa NF-e');
select pg_temp.ok(not lin_nfe_xml_pode('46469501000112/nfe/x.xml'), 'linum 3.9: vendedora não lê o XML do Buscador');
select pg_temp.como('00000000-0000-0000-0000-00000000000d');   -- Estoque
select pg_temp.ok(lin_nfe_xml_pode('46469501000112/nfe/x.xml') and not lin_nfe_xml_pode('46469501000112/nfse/x.xml') and not lin_nfe_xml_pode('88888888000188/nfe/x.xml'),
  'linum 3.9: Estoque lê só o XML de NF-e da Linum');
select pg_temp.ok((select (e ->> 'para_linum')::bool and e ->> 'numero' = '12345' and e -> 'valor' = 'null' and jsonb_array_length(e -> 'itens') = 3
    and e -> 'itens' -> 0 ->> 'custo' is null and e -> 'itens' -> 0 ->> 'valor' is null from (select lin_nfe_compra_previa((select v from nfc_x where k = 'xml')) e) x),
  'linum 3.9: prévia lê a nota e não mostra valores ao Estoque');
select pg_temp.como('00000000-0000-0000-0000-00000000000b');   -- Dono
select pg_temp.ok((select e -> 'itens' -> 0 ->> 'valor' = '312.00' and e -> 'itens' -> 0 ->> 'custo' = '104.00' and e -> 'itens' -> 1 ->> 'valor' = '104.00'
    from (select lin_nfe_compra_previa((select v from nfc_x where k = 'xml')) e) x),
  'linum 3.9: valor do item = produto − desconto + frete + IPI + ST');
select pg_temp.erro2(format($$select lin_nfe_compra_importar(jsonb_build_object('xml', %L, 'loja_id', %L, 'itens', '[{"item":1,"acao":"pular"}]'::jsonb))$$,
  (select v from nfc_x where k = 'xml_outro'), (select v from nfc_x where k = 'ipa')), 'não foi emitida para a Linum', 'linum 3.9: nota de outro destinatário recusada');
select pg_temp.erro2(format($$select lin_nfe_compra_importar(jsonb_build_object('xml', %L, 'loja_id', %L, 'itens', '[{"item":1,"acao":"nova","descricao":"Colar"},{"item":2,"acao":"pular"}]'::jsonb))$$,
  (select v from nfc_x where k = 'xml'), (select v from nfc_x where k = 'ipa')), 'diga o que fazer', 'linum 3.9: todo item da nota precisa de uma decisão');
select pg_temp.erro2(format($$select lin_nfe_compra_importar(jsonb_build_object('xml', %L, 'loja_id', %L, 'itens', '[{"item":1,"acao":"nova","descricao":"Colar"},{"item":2,"acao":"pular"},{"item":3,"acao":"nova","descricao":"Emb"}]'::jsonb))$$,
  (select v from nfc_x where k = 'xml'), (select v from nfc_x where k = 'ipa')), 'não é inteira', 'linum 3.9: quantidade fracionada pede quantas peças entram');
select pg_temp.erro2(format($$select lin_nfe_compra_importar(jsonb_build_object('xml', %L, 'origem', 'buscador', 'loja_id', %L, 'itens', '[{"item":1,"acao":"pular"}]'::jsonb))$$,
  (select v from nfc_x where k = 'xml'), (select v from nfc_x where k = 'ipa')), 'não encontrada no Buscador', 'linum 3.9: origem Buscador confere a nota no Buscador');
select pg_temp.como('00000000-0000-0000-0000-00000000000d');   -- o Estoque importa
insert into nfc_x values ('r1', lin_nfe_compra_importar(jsonb_build_object('xml', (select v from nfc_x where k = 'xml'), 'loja_id', (select v from nfc_x where k = 'ipa'),
  'fornecedor', 'Biju Teste', 'itens', jsonb_build_array(
    jsonb_build_object('item', 1, 'acao', 'nova', 'referencia', 'CO9001', 'descricao', 'Colar teste dourado', 'categoria', 'Colar', 'cor', 'Dourado'),
    jsonb_build_object('item', 2, 'acao', 'nova', 'referencia', '', 'descricao', 'Brinco teste'),
    jsonb_build_object('item', 3, 'acao', 'pular'))))::text);
select pg_temp.ok((select (v::jsonb ->> 'pecas')::int = 5 and v::jsonb -> 'itens' -> 0 ->> 'custo' is null from nfc_x where k = 'r1'), 'linum 3.9: Estoque importa e não vê o custo na resposta');
reset role;
select pg_temp.ok((select p.preco_custo = 104 and p.preco_venda = 0 and p.fornecedor = 'Biju Teste' and p.categoria = 'Colar' and v.cor = 'Dourado' and v.tamanho = 'Único'
    and e.quantidade = 3 from lin_produtos p join lin_variantes v on v.produto_id = p.id join lin_estoque e on e.variante_id = v.id and e.loja_id = (select v from nfc_x where k = 'ipa')::uuid
    where p.referencia = 'CO9001'), 'linum 3.9: peça nova com custo da nota, preço R$ 0 e estoque na loja');
select pg_temp.ok((select p.referencia like 'NOVA-%' and p.preco_custo = 52 from lin_produtos p where p.descricao = 'Brinco teste'), 'linum 3.9: sem referência = provisória; ST entra no custo');
select pg_temp.ok((select c.mp_metro = 104 and c.gasto = 1 and c.custo = 104 and c.qtd = 3 and c.materia like 'Comprado pronto%' and c.observacoes like '%12345%'
    from lin_custos c where c.ficha = 'CO9001'), 'linum 3.9: ficha de custo da peça nova (matéria-prima = custo, gasto 1)');
select pg_temp.ok((select count(*) = 2 and bool_and(m.tipo = 'entrada' and m.nfe_compra_id is not null and m.observacao like 'Compra NF-e 12345%')
    from lin_movimentos m where m.nfe_compra_id = (select (v::jsonb ->> 'id')::bigint from nfc_x where k = 'r1')), 'linum 3.9: entradas ligadas à importação');
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'linum_nfe_compra_importada' and detalhes ->> 'chave' = '33261299888777000166550010000123451000012345'
    and detalhes ->> 'papel_linum' = 'estoque' and detalhes ->> 'valor' is null and detalhes::text !~ '"custo"'), 'linum 3.9: auditoria com a chave, sem valores do Estoque');
select pg_temp.ok((select pecas = 5 and jsonb_array_length(itens) = 3 and origem = 'arquivo' from lin_nfe_compras where numero = '12345'), 'linum 3.9: importação registrada');
set role authenticated;
select pg_temp.erro2(format($$select lin_nfe_compra_importar(jsonb_build_object('xml', %L, 'loja_id', %L, 'itens', '[{"item":1,"acao":"pular"}]'::jsonb))$$,
  (select v from nfc_x where k = 'xml'), (select v from nfc_x where k = 'ipa')), 'já foi importada', 'linum 3.9: a mesma nota não entra duas vezes');
select pg_temp.erro2($$select * from lin_nfe_compras$$, 'permission denied', 'linum 3.9: a tela não lê a tabela direto');
-- segunda nota: liga a peça que já existe (outra cor = cor nova; mesma cor = soma) e a Dona atualiza o custo
select pg_temp.como('00000000-0000-0000-0000-00000000000b');
insert into nfc_x values ('r2', lin_nfe_compra_importar(jsonb_build_object('xml', (select v from nfc_x where k = 'xml2'), 'loja_id', (select v from nfc_x where k = 'gav'),
  'itens', jsonb_build_array(
    jsonb_build_object('item', 1, 'acao', 'variante', 'variante_id', (select v.id from lin_variantes v join lin_produtos p on p.id = v.produto_id where p.referencia = 'CO9001'), 'atualizar_custo', false),
    jsonb_build_object('item', 2, 'acao', 'produto', 'produto_id', (select id from lin_produtos where descricao = 'Brinco teste'), 'cor', 'Prata', 'tamanho', 'Único'),
    jsonb_build_object('item', 3, 'acao', 'nova', 'descricao', 'Embalagem teste', 'quantidade', 4))))::text);
reset role;
select pg_temp.ok((select e.quantidade = 3 from lin_estoque e join lin_variantes v on v.id = e.variante_id join lin_produtos p on p.id = v.produto_id
    where p.referencia = 'CO9001' and e.loja_id = (select v from nfc_x where k = 'gav')::uuid), 'linum 3.9: peça existente entra na outra loja');
select pg_temp.ok((select count(*) = 2 from lin_variantes v join lin_produtos p on p.id = v.produto_id where p.descricao = 'Brinco teste'), 'linum 3.9: cor nova de peça existente');
select pg_temp.ok((select count(*) = 1 from lin_custos where produto_id = (select id from lin_produtos where descricao = 'Brinco teste')), 'linum 3.9: peça que já tem ficha não ganha outra');
select pg_temp.ok((select preco_custo = 2.5 from lin_produtos where descricao = 'Embalagem teste'), 'linum 3.9: quantidade informada divide o custo (10 ÷ 4)');
select pg_temp.erro2($$update lin_nfe_compras set pecas = 1$$, 'não se altera', 'linum 3.9: importação não se altera');
select pg_temp.erro2($$delete from lin_nfe_compras$$, 'não se altera', 'linum 3.9: importação não se apaga');
set role authenticated;
select pg_temp.ok((select jsonb_array_length(e -> 'importadas') = 2 and e -> 'importadas' -> 0 ->> 'valor' is not null from (select lin_nfe_compras_ler() e) x), 'linum 3.9: Dona vê as importações com valor');
select pg_temp.como('00000000-0000-0000-0000-00000000000d');
select pg_temp.ok((select e -> 'importadas' -> 0 ->> 'valor' is null and (e -> 'importadas' -> 0 -> 'itens')::text !~ '"custo"' from (select lin_nfe_compras_ler() e) x), 'linum 3.9: Estoque vê sem valores');
reset role;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- Linum 3.10: contagem de estoque
reset role;
reset request.jwt.claim.sub;
create temp table cnt_x (k text primary key, v text);
grant all on cnt_x to authenticated;
insert into cnt_x select 'v', v.id::text from lin_variantes v join lin_produtos p on p.id = v.produto_id where p.referencia = 'CO9001';
insert into cnt_x select 'v2', v.id::text from lin_variantes v join lin_produtos p on p.id = v.produto_id where p.descricao = 'Brinco teste' limit 1;
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2(format($$select lin_contagem_abrir(%L)$$, (select v from nfc_x where k = 'ipa')), 'Somente o Dono ou o Estoque', 'linum 3.10: vendedora não faz contagem');
select pg_temp.ok((select count(*) = 0 from lin_contagens), 'linum 3.10: vendedora não lê as contagens');
select pg_temp.como('00000000-0000-0000-0000-00000000000d');
insert into cnt_x values ('c', lin_contagem_abrir((select v from nfc_x where k = 'ipa')::uuid, 'contagem de dezembro')::text);
select pg_temp.erro2(format($$select lin_contagem_abrir(%L)$$, (select v from nfc_x where k = 'ipa')), 'continue nela', 'linum 3.10: uma contagem aberta por loja');
select pg_temp.ok((select (r ->> 'gravados')::int = 1 and (r ->> 'total')::int = 1 from (select lin_contagem_salvar((select v from cnt_x where k = 'c')::bigint,
  jsonb_build_array(jsonb_build_object('variante_id', (select v from cnt_x where k = 'v'), 'contado', '2'))) r) x), 'linum 3.10: grava só o que foi digitado');
select pg_temp.ok((select contado = 2 and sistema = 3 and por_nome <> '' from lin_contagem_itens where variante_id = (select v from cnt_x where k = 'v')::uuid),
  'linum 3.10: guarda o número do sistema no momento da digitação');
-- dia seguinte: digita outra peça; a primeira continua
select pg_temp.ok((select (r ->> 'total')::int = 2 from (select lin_contagem_salvar((select v from cnt_x where k = 'c')::bigint,
  jsonb_build_array(jsonb_build_object('variante_id', (select v from cnt_x where k = 'v2'), 'contado', 0))) r) x), 'linum 3.10: continua em etapas (zero também conta)');
select pg_temp.ok((select (r ->> 'gravados')::int = 0 from (select lin_contagem_salvar((select v from cnt_x where k = 'c')::bigint,
  jsonb_build_array(jsonb_build_object('variante_id', (select v from cnt_x where k = 'v'), 'contado', '2'))) r) x), 'linum 3.10: mesmo número não regrava');
select pg_temp.ok((select (r ->> 'retirados')::int = 1 and (r ->> 'total')::int = 1 from (select lin_contagem_salvar((select v from cnt_x where k = 'c')::bigint,
  jsonb_build_array(jsonb_build_object('variante_id', (select v from cnt_x where k = 'v2'), 'contado', ''))) r) x), 'linum 3.10: apagar o número tira o digitado');
select pg_temp.erro2(format($$select lin_contagem_salvar(%s, '[{"variante_id":"%s","contado":"-1"}]')$$, (select v from cnt_x where k = 'c'), (select v from cnt_x where k = 'v')), 'inválida', 'linum 3.10: quantidade inválida recusada');
reset role;
select pg_temp.ok((select quantidade = 3 from lin_estoque where variante_id = (select v from cnt_x where k = 'v')::uuid and loja_id = (select v from nfc_x where k = 'ipa')::uuid),
  'linum 3.10: contagem não mexe no estoque');
set role authenticated;
select pg_temp.erro2($$insert into lin_contagem_itens (contagem_id, variante_id, contado) values (1, gen_random_uuid(), 1)$$, 'permission denied', 'linum 3.10: a tela não grava direto');
select pg_temp.erro2(format($$select lin_contagem_encerrar(%s, 'cancelar', '')$$, (select v from cnt_x where k = 'c')), 'motivo', 'linum 3.10: cancelar exige o motivo');
select lin_contagem_encerrar((select v from cnt_x where k = 'c')::bigint, 'concluir');
select pg_temp.erro2(format($$select lin_contagem_salvar(%s, '[{"variante_id":"%s","contado":"5"}]')$$, (select v from cnt_x where k = 'c'), (select v from cnt_x where k = 'v')), 'já foi encerrada', 'linum 3.10: contagem concluída não muda');
select pg_temp.ok(lin_contagem_abrir((select v from nfc_x where k = 'ipa')::uuid) > 0, 'linum 3.10: concluída, a loja pode abrir outra');
reset role;
select pg_temp.erro2($$delete from lin_contagens$$, 'não se apaga', 'linum 3.10: contagem não se apaga');
select pg_temp.ok((select count(*) filter (where acao = 'linum_contagem_aberta') = 2 and count(*) filter (where acao = 'linum_contagem_digitada') = 3
    and count(*) filter (where acao = 'linum_contagem_concluida' and (detalhes ->> 'com_diferenca')::int = 1) = 1 from auditoria where acao like 'linum_contagem_%'),
  'linum 3.10: abrir, digitar e concluir vão para a auditoria');
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- Linum 3.11: hora da contagem por peça
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000d');
insert into cnt_x select 'c2', id::text from lin_contagens where situacao = 'aberta' and loja_id = (select v from nfc_x where k = 'ipa')::uuid;
insert into cnt_x values ('antes', clock_timestamp()::text);
select lin_movimentar((select v from cnt_x where k = 'v')::uuid, (select v from nfc_x where k = 'ipa')::uuid, 'saida', 1, null, 'venda depois da contagem (teste)');
select lin_contagem_salvar((select v from cnt_x where k = 'c2')::bigint, jsonb_build_array(
  jsonb_build_object('variante_id', (select v from cnt_x where k = 'v'), 'contado', '3', 'contado_em', (select v from cnt_x where k = 'antes'))));
select pg_temp.ok((select sistema = 3 and contado = 3 and contado_em = (select v from cnt_x where k = 'antes')::timestamptz from lin_contagem_itens
    where contagem_id = (select v from cnt_x where k = 'c2')::bigint and variante_id = (select v from cnt_x where k = 'v')::uuid),
  'linum 3.11: sistema = estoque NA HORA da contagem (a saída depois não conta)');
select pg_temp.ok((select jsonb_array_length(d) = 1 and d -> 0 ->> 'tipo' = 'saida' and (d -> 0 ->> 'efeito')::int = -1 from (select lin_contagem_depois((select v from cnt_x where k = 'c2')::bigint) d) x),
  'linum 3.11: mostra o que mudou depois da contagem');
select pg_temp.ok((select (r ->> 'gravados')::int = 1 from (select lin_contagem_salvar((select v from cnt_x where k = 'c2')::bigint, jsonb_build_array(
  jsonb_build_object('variante_id', (select v from cnt_x where k = 'v'), 'contado', '3', 'contado_em', now()::text))) r) x), 'linum 3.11: mudar só a hora regrava');
select pg_temp.ok((select sistema = 2 from lin_contagem_itens where contagem_id = (select v from cnt_x where k = 'c2')::bigint and variante_id = (select v from cnt_x where k = 'v')::uuid),
  'linum 3.11: com a hora de agora, o sistema já desconta a saída');
select pg_temp.erro2(format($$select lin_contagem_salvar(%s, '[{"variante_id":"%s","contado":"1","contado_em":"%s"}]')$$, (select v from cnt_x where k = 'c2'), (select v from cnt_x where k = 'v'), (now() + interval '1 hour')::text),
  'ainda não chegou', 'linum 3.11: hora no futuro recusada');
select pg_temp.erro2(format($$select lin_contagem_salvar(%s, '[{"variante_id":"%s","contado":"1","contado_em":"%s"}]')$$, (select v from cnt_x where k = 'c2'), (select v from cnt_x where k = 'v'), (now() - interval '3 days')::text),
  'antes do dia em que a contagem foi aberta', 'linum 3.11: hora antes da abertura recusada');
select pg_temp.erro2(format($$select lin_contagem_salvar(%s, '[{"variante_id":"%s","contado":"1","contado_em":"ontem"}]')$$, (select v from cnt_x where k = 'c2'), (select v from cnt_x where k = 'v')),
  'Hora da contagem inválida', 'linum 3.11: hora inválida recusada');
select pg_temp.ok(_lin_mov_efeito('transferencia', 2, null, null, 'a0000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000002', 'a0000000-0000-0000-0000-000000000002') = 2
  and _lin_mov_efeito('ajuste', 0, 5, 3, 'a0000000-0000-0000-0000-000000000001', null, 'a0000000-0000-0000-0000-000000000001') = -2
  and _lin_mov_efeito('cond_volta', 1, null, null, 'a0000000-0000-0000-0000-000000000001', null, 'a0000000-0000-0000-0000-000000000001') = 1
  and _lin_mov_efeito('venda', 1, null, null, 'a0000000-0000-0000-0000-000000000001', null, 'a0000000-0000-0000-0000-000000000002') = 0,
  'linum 3.11: efeito de cada tipo de movimentação na loja');
reset role;
-- linum 3.12: atualizar o estoque de uma peça pela contagem
insert into cnt_x values ('p', (select produto_id::text from lin_variantes where id = (select v from cnt_x where k = 'v')::uuid));
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000d');
select pg_temp.ok((select (i ->> 'contado')::int = 3 and (i ->> 'atual')::int = 2 and (i ->> 'alvo')::int = 3 and (i ->> 'depois')::int = 0
    from jsonb_array_elements(lin_contagem_ajuste_previa((select v from cnt_x where k = 'c2')::bigint, (select v from cnt_x where k = 'p')::uuid) -> 'itens') i
    where i ->> 'variante_id' = (select v from cnt_x where k = 'v')), 'linum 3.12: prévia mostra contado, estoque agora e o que fica');
select lin_movimentar((select v from cnt_x where k = 'v')::uuid, (select v from nfc_x where k = 'ipa')::uuid, 'saida', 1, null, 'outra venda depois da contagem (teste)');
select pg_temp.ok((select (i ->> 'atual')::int = 1 and (i ->> 'depois')::int = -1 and (i ->> 'alvo')::int = 2 and jsonb_array_length(i -> 'movs') = 1
    from jsonb_array_elements(lin_contagem_ajuste_previa((select v from cnt_x where k = 'c2')::bigint, (select v from cnt_x where k = 'p')::uuid) -> 'itens') i
    where i ->> 'variante_id' = (select v from cnt_x where k = 'v')), 'linum 3.12: venda depois da contagem entra na conta (contado 3 − 1 = fica 2)');
select pg_temp.erro2(format($$select lin_contagem_ajustar(%s, '%s', '{"%s": 2}')$$, (select v from cnt_x where k = 'c2'), (select v from cnt_x where k = 'p'), (select v from cnt_x where k = 'v')),
  'mudou enquanto você conferia', 'linum 3.12: estoque mudou desde a prévia = recusa e pede para conferir de novo');
select pg_temp.ok((select (r ->> 'ajustes')::int >= 1 from (select lin_contagem_ajustar((select v from cnt_x where k = 'c2')::bigint, (select v from cnt_x where k = 'p')::uuid,
  jsonb_build_object((select v from cnt_x where k = 'v'), 1)) r) x), 'linum 3.12: atualiza o estoque da peça');
reset role;
select pg_temp.ok((select quantidade = 2 from lin_estoque where variante_id = (select v from cnt_x where k = 'v')::uuid and loja_id = (select v from nfc_x where k = 'ipa')::uuid),
  'linum 3.12: estoque fica = contado + o que mudou depois');
select pg_temp.ok((select count(*) = 1 from lin_movimentos where contagem_id = (select v from cnt_x where k = 'c2')::bigint and variante_id = (select v from cnt_x where k = 'v')::uuid
    and tipo = 'ajuste' and antes = 1 and depois = 2 and observacao like 'Contagem nº%'), 'linum 3.12: o ajuste fica nas movimentações com a contagem');
select pg_temp.ok((select ajustado_em is not null and ajuste_antes = 1 and ajuste_depois = 2 from lin_contagem_itens
    where contagem_id = (select v from cnt_x where k = 'c2')::bigint and variante_id = (select v from cnt_x where k = 'v')::uuid), 'linum 3.12: a cor/tamanho fica marcada como atualizada');
select pg_temp.ok(exists (select 1 from auditoria where acao = 'linum_contagem_ajustada' and detalhes ->> 'contagem' = (select v from cnt_x where k = 'c2')), 'linum 3.12: auditoria do ajuste pela contagem');
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000d');
select pg_temp.ok((select (r ->> 'ajustes')::int = 0 from (select lin_contagem_ajustar((select v from cnt_x where k = 'c2')::bigint, (select v from cnt_x where k = 'p')::uuid, '{}') r) x),
  'linum 3.12: atualizar de novo não ajusta duas vezes (o próprio ajuste não conta como mudança depois)');
select pg_temp.ok((select jsonb_array_length(d) = 1 from (select lin_contagem_depois((select v from cnt_x where k = 'c2')::bigint) d) x), 'linum 3.12: "depois da contagem" não mostra o ajuste da própria contagem');
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2(format($$select lin_contagem_ajuste_previa(%s, '%s')$$, (select v from cnt_x where k = 'c2'), (select v from cnt_x where k = 'p')), 'Somente o Dono ou o Estoque', 'linum 3.12: vendedora não atualiza pela contagem');
select pg_temp.como('00000000-0000-0000-0000-00000000000d');
select lin_contagem_encerrar((select v from cnt_x where k = 'c2')::bigint, 'cancelar', 'teste da 3.12');
select pg_temp.erro2(format($$select lin_contagem_ajustar(%s, '%s', '{}')$$, (select v from cnt_x where k = 'c2'), (select v from cnt_x where k = 'p')), 'já foi encerrada', 'linum 3.12: contagem encerrada não atualiza');
-- linum 3.21: o Estoque registra a venda em nome de outra vendedora (apoio na digitação)
reset role;
update lin_produtos set preco_venda = 100 where referencia = 'CO9001';
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2(format($$select lin_venda_registrar('{"loja_id": "%s", "vendedora_id": "00000000-0000-0000-0000-00000000000d",
  "itens": [{"variante_id": "%s", "quantidade": 1}], "pagamentos": [{"forma": "dinheiro", "valor": 100}]}')$$,
  (select v from nfc_x where k = 'ipa'), (select v from cnt_x where k = 'v')), 'só registra as próprias vendas', 'linum 3.21: vendedora continua sem registrar em nome de outra');
select pg_temp.como('00000000-0000-0000-0000-00000000000d');
create temp table est_vd as select lin_venda_registrar(format('{"loja_id": "%s", "vendedora_id": "00000000-0000-0000-0000-00000000000c",
  "itens": [{"variante_id": "%s", "quantidade": 1}], "pagamentos": [{"forma": "dinheiro", "valor": 100}]}',
  (select v from nfc_x where k = 'ipa'), (select v from cnt_x where k = 'v'))::jsonb) id;
select pg_temp.ok((select vendedora_id = '00000000-0000-0000-0000-00000000000c' and criado_por = '00000000-0000-0000-0000-00000000000d'
    from lin_vendas where id = (select id from est_vd)), 'linum 3.21: Estoque registra a venda em nome da vendedora (quem digitou fica guardado)');
select pg_temp.ok((select count(*) = 1 from lin_venda_itens where venda_id = (select id from est_vd)), 'linum 3.21: quem digitou vê a venda e as peças');
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.ok(exists (select 1 from lin_vendas where id = (select id from est_vd)), 'linum 3.21: a vendedora vê a venda feita em nome dela');
reset role;
reset request.jwt.claim.sub;
-- festas: confirmação de presença (site/marina/)
reset role;
insert into fes_eventos (slug, titulo, quando, prazo) values ('teste-festa', 'Festa teste', now() + interval '60 days', current_date + 30),
  ('teste-fechada', 'Festa fechada', now() + interval '10 days', current_date - 2);
set request.headers = '{"x-forwarded-for":"200.77.1.1","user-agent":"Conv/1.0"}';
set role anon;
select pg_temp.erro2($$select id from fes_respostas$$, 'permission denied', 'festas: anon não lê as respostas direto');
select pg_temp.ok((fes_confirmar('{"evento":"teste-festa","nome":"Ana  Souza","whatsapp":"(21) 99999-1111","vai":true,"adultos":2,"criancas":[{"idade":4},{"idade":1}]}') ->> 'atualizada') = 'false', 'festas: convidado confirma sem login');
select pg_temp.ok((fes_confirmar('{"evento":"teste-festa","nome":"Ana Souza","whatsapp":"5521999991111","vai":false}') ->> 'atualizada') = 'true', 'festas: mesmo WhatsApp atualiza a resposta (não duplica)');
select pg_temp.erro2($$select fes_confirmar('{"evento":"teste-fechada","nome":"Bia","whatsapp":"21988887777","vai":true,"adultos":1}')$$, 'prazo para confirmar terminou', 'festas: depois do prazo recusa');
select pg_temp.erro2($$select fes_confirmar('{"evento":"teste-festa","nome":"Bia","whatsapp":"123","vai":true,"adultos":1}')$$, 'WhatsApp com DDD', 'festas: WhatsApp inválido recusado');
select pg_temp.erro2($$select fes_confirmar('{"evento":"teste-festa","nome":"Bia","whatsapp":"21988887777","vai":true,"adultos":0}')$$, 'quantas pessoas', 'festas: vai sem ninguém recusado');
select pg_temp.erro2($$select fes_confirmar('{"evento":"teste-festa","nome":"Bia","whatsapp":"21988887777","vai":true,"adultos":1,"criancas":[{"idade":30}]}')$$, 'idade de cada criança', 'festas: idade de criança inválida recusada');
select pg_temp.erro2($$select fes_respostas_ler('teste-festa')$$, 'permission denied', 'festas: anon não lê a lista');
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2($$select fes_respostas_ler('teste-festa')$$, 'não gerencia esta festa', 'festas: login comum não lê a lista');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select pg_temp.ok((select jsonb_array_length(r -> 'respostas') = 1 and (r -> 'respostas' -> 0 ->> 'vai') = 'false' and (r -> 'respostas' -> 0 ->> 'envios') = '2'
  and (r -> 'respostas' -> 0 ->> 'adultos') = '0' from (select fes_respostas_ler('teste-festa') r) x), 'festas: admin lê a lista com a resposta atualizada');
reset role;
select pg_temp.ok((select count(*) = 1 from fes_eventos where slug = 'marina-2' and prazo = '2026-12-25'), 'festas: festa da Marina cadastrada com prazo 25/12');
set role anon;
select pg_temp.ok((select count(*) from generate_series(1,8) g, lateral (select fes_confirmar(format('{"evento":"teste-festa","nome":"Xu","whatsapp":"219777700%s","vai":false}', lpad(g::text,2,'0'))::jsonb)) y) = 8, 'festas: até 10 envios por hora');
select pg_temp.erro2($$select fes_confirmar('{"evento":"teste-festa","nome":"Yu","whatsapp":"21966665555","vai":false}')$$, 'Muitas respostas', 'festas: limite por IP');
reset role;
-- festas: mural de mensagens (site/marina/mural.html)
set request.headers = '{"x-forwarded-for":"200.77.2.2","user-agent":"Conv/1.0"}';
set role anon;
select pg_temp.erro2($$select id from fes_mensagens$$, 'permission denied', 'mural: anon não lê a tabela direto');
select pg_temp.ok((fes_mensagem_enviar('{"evento":"teste-festa","nome":"Tia  Lu","texto":"Parabéns, Marina!"}') ->> 'id') is not null, 'mural: convidado deixa mensagem sem login');
select pg_temp.ok((fes_mensagem_enviar('{"evento":"teste-festa","nome":"Tia Lu","texto":"Parabéns, Marina!"}') ->> 'repetida') = 'true', 'mural: mesma mensagem não duplica');
select pg_temp.ok((fes_mensagem_enviar('{"evento":"teste-festa","nome":"Robô","texto":"spam","site":"x"}') ->> 'id') is null, 'mural: campo escondido (robô) não grava');
select pg_temp.erro2($$select fes_mensagem_enviar('{"evento":"teste-festa","nome":"Bia","texto":""}')$$, 'Escreva a mensagem', 'mural: mensagem vazia recusada');
select pg_temp.erro2($$select fes_mensagem_enviar(jsonb_build_object('evento','teste-festa','nome','Bia','texto',repeat('a',501)))$$, 'até 500', 'mural: mensagem longa recusada');
select pg_temp.ok((fes_confirmar('{"evento":"teste-festa","nome":"Caio","whatsapp":"21955554444","vai":true,"adultos":1,"recado":"Beijo, Marina!"}') ->> 'ok') = 'true', 'mural: recado da confirmação');
select pg_temp.ok((select jsonb_array_length(m) = 2 and m::text like '%Beijo, Marina!%' and m::text like '%Tia Lu%' and m::text not like '%2195555%'
  from (select fes_mural('teste-festa') m) x), 'mural: mostra mensagens e recados, sem o WhatsApp');
select pg_temp.erro2($$select fes_mural_ocultar('mural', 1, true)$$, 'permission denied', 'mural: anon não esconde');
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2($$select fes_mural_ocultar('mural', (select 1::bigint), true)$$, 'Somente quem gerencia', 'mural: login comum não esconde');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select fes_mural_ocultar(m ->> 'origem', (m ->> 'id')::bigint, true) from jsonb_array_elements(fes_mural('teste-festa')) m where m ->> 'nome' = 'Caio';
select pg_temp.ok((select jsonb_array_length(m) = 2 and m::text like '%"oculta": true%' from (select fes_mural('teste-festa') m) x), 'mural: admin vê a escondida marcada');
reset request.jwt.claim.sub;
set role anon;
select pg_temp.ok((select jsonb_array_length(m) = 1 and m::text not like '%Beijo%' from (select fes_mural('teste-festa') m) x), 'mural: escondida some para o convidado');
reset role;
-- festas: quem gerencia a festa (login próprio, sem ser admin)
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2($$select fes_gestor_salvar('teste-festa', 'outro@x.com', true)$$, 'Somente a equipe Nervia', 'gestores: login comum não se inclui');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select pg_temp.erro2($$select fes_gestor_salvar('teste-festa', 'naoexiste@x.com', true)$$, 'Não há login', 'gestores: e-mail sem login recusado');
select pg_temp.ok((fes_gestor_salvar('teste-festa', ' OUTRO@x.com ', true) ->> 'ok') = 'true', 'gestores: admin inclui pelo e-mail');
select pg_temp.ok((select jsonb_array_length(r -> 'gestores') = 1 and r -> 'gestores' -> 0 ->> 'email' = 'outro@x.com' from (select fes_respostas_ler('teste-festa') r) x), 'gestores: admin vê quem gerencia');
reset role;
select pg_temp.ok((select count(*) = 1 from auditoria where acao = 'festa_gestor_incluido' and detalhes ->> 'email' = 'outro@x.com'), 'gestores: inclusão na auditoria');
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.ok((select jsonb_array_length(r -> 'respostas') > 0 and (r ->> 'admin') = 'false' and r -> 'gestores' = 'null'::jsonb from (select fes_respostas_ler('teste-festa') r) x), 'gestores: quem gerencia lê as respostas (sem a lista de gestores)');
select pg_temp.ok((select jsonb_array_length(fes_mural('teste-festa')) = 2), 'gestores: vê a mensagem escondida no mural');
select fes_mural_ocultar(m ->> 'origem', (m ->> 'id')::bigint, false) from jsonb_array_elements(fes_mural('teste-festa')) m where m ->> 'nome' = 'Caio';
reset role;
select pg_temp.ok((select not recado_oculto from fes_respostas where nome = 'Caio'), 'gestores: quem gerencia mostra de novo');
set role authenticated;
select pg_temp.erro2($$select fes_respostas_ler('marina-2')$$, 'não gerencia esta festa', 'gestores: só a festa liberada');
select pg_temp.erro2($$select evento from fes_gestores$$, 'permission denied', 'gestores: tabela não legível pela tela');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select fes_gestor_salvar('teste-festa', 'outro@x.com', false);
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2($$select fes_respostas_ler('teste-festa')$$, 'não gerencia esta festa', 'gestores: retirado perde o acesso');
reset role;
reset request.headers;
reset request.jwt.claim.sub;
-- NVKaraoke: chave de liberação (uma chave = um aparelho)
set request.headers = '{"x-forwarded-for":"200.77.9.9","user-agent":"TV/1.0"}';
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2($$select kar_chave_criar('Sala')$$, 'Somente a equipe Nervia', 'karaoke: login comum não cria chave');
select pg_temp.erro2($$select kar_chaves_ler()$$, 'Somente a equipe Nervia', 'karaoke: login comum não vê as chaves');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
create temp table kk as select kar_chave_criar('Sala da família') a, kar_chave_criar('Casa da avó', current_date + 40) b;
grant select on kk to anon;
select pg_temp.ok((select a ->> 'codigo' ~ '^NVK-[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$' and a ->> 'codigo' <> b ->> 'codigo' from kk), 'karaoke: admin cria chaves diferentes');
select pg_temp.erro2($$select kar_chave_criar('Velha', current_date - 5)$$, 'validade já passou', 'karaoke: validade no passado recusada');
reset role; reset request.jwt.claim.sub;
set role anon;
select pg_temp.erro2($$select codigo from kar_chaves$$, 'permission denied', 'karaoke: anon não lê as chaves');
select pg_temp.erro2($$select kar_chaves_ler()$$, 'permission denied', 'karaoke: anon não chama o painel');
select pg_temp.ok(kar_conferir(repeat('a', 64)) ->> 'ok' = 'false', 'karaoke: aparelho sem chave não passa');
select pg_temp.ok(kar_ativar('NVK-AAAA-AAAA', repeat('a', 64)) ->> 'mensagem' like 'Chave não encontrada%', 'karaoke: código errado recusado');
select pg_temp.ok((select kar_ativar(lower(replace(a ->> 'codigo', '-', ' ')), repeat('a', 64)) ->> 'ok' = 'true' from kk), 'karaoke: ativa com minúsculas e sem traço');
select pg_temp.ok((select kar_ativar(substr(a ->> 'codigo', 5), repeat('a', 64)) ->> 'ok' = 'true' from kk), 'karaoke: mesmo aparelho digita de novo, sem o NVK');
select pg_temp.ok((select kar_ativar(a ->> 'codigo', repeat('b', 64)) ->> 'mensagem' like '%em outro aparelho%' from kk), 'karaoke: a mesma chave não serve em outro aparelho');
select pg_temp.ok(kar_conferir(repeat('a', 64)) ->> 'ok' = 'true' and kar_conferir(repeat('b', 64)) ->> 'ok' = 'false', 'karaoke: só o aparelho da chave passa');
reset role;
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select kar_chave_acao((a ->> 'id')::bigint, 'bloquear') from kk;
select pg_temp.ok((select kar_conferir(repeat('a', 64)) ->> 'mensagem' like '%bloqueada%'), 'karaoke: bloqueada para na hora');
select kar_chave_acao((a ->> 'id')::bigint, 'desbloquear') from kk;
select kar_chave_acao((a ->> 'id')::bigint, 'liberar') from kk;
select pg_temp.ok((select kar_conferir(repeat('a', 64)) ->> 'ok' = 'false' and kar_ativar(a ->> 'codigo', repeat('b', 64)) ->> 'ok' = 'true' from kk), 'karaoke: liberada, passa para o aparelho novo e sai do antigo');
select pg_temp.ok((select jsonb_array_length(r) = 2 and r::text not like '%aparelho_hash%' and (r -> 1 ->> 'em_uso') = 'true' from (select kar_chaves_ler() r) x), 'karaoke: painel lista sem o segredo do aparelho');
reset role;
update kar_chaves set valida_ate = current_date - 3 where nome = 'Sala da família';
select pg_temp.ok(kar_conferir(repeat('b', 64)) ->> 'mensagem' like '%venceu em%', 'karaoke: chave vencida para');
select pg_temp.ok((select count(*) from auditoria where acao like 'karaoke_chave_%') = 7, 'karaoke: tudo na auditoria');
set role anon;
select pg_temp.ok((select count(*) from generate_series(1, 9) g where kar_ativar('NVK-ZZZZ-ZZZ' || g, repeat('c', 64)) ->> 'ok' = 'false') = 9, 'karaoke: tentativas erradas contadas');
select pg_temp.ok((select kar_ativar(b ->> 'codigo', repeat('c', 64)) ->> 'mensagem' like 'Muitas tentativas%' from kk), 'karaoke: muitas tentativas = espera');
reset role;
-- listas do YouTube
set role anon;
select pg_temp.ok((select jsonb_array_length(r) = 7 and r -> 2 ->> 'ref' = '@cante_karaoke' and not (r -> 0) ? 'criada_por' from (select kar_listas_ler() r) x), 'karaoke: todos veem as listas');
select pg_temp.erro2($$select kar_lista_salvar('@novo', 'Novo')$$, 'permission denied', 'karaoke: anon não inclui lista');
reset role;
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-00000000000c');
select pg_temp.erro2($$select kar_lista_salvar('@novo', 'Novo')$$, 'Somente a equipe Nervia', 'karaoke: login comum não inclui lista');
select pg_temp.erro2($$select kar_lista_excluir(1)$$, 'Somente a equipe Nervia', 'karaoke: login comum não tira lista');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select pg_temp.erro2($$select kar_lista_salvar('https://x.com', 'Novo')$$, 'inválido', 'karaoke: referência estranha recusada');
select pg_temp.erro2($$select kar_lista_salvar('@Cante_Karaoke', 'De novo')$$, 'já está guardada', 'karaoke: canal repetido recusado');
select kar_lista_salvar('@novo_canal', ' Novo ');
select kar_lista_excluir((l ->> 'id')::bigint) from jsonb_array_elements(kar_listas_ler()) l where l ->> 'nome' = 'Novo';
select pg_temp.ok(jsonb_array_length(kar_listas_ler()) = 7 and (select count(*) from auditoria where acao like 'karaoke_lista_%') = 2, 'karaoke: inclui e tira lista, com auditoria');
reset role;
-- ---------------------------------------------------------------- Nervia Studio (std_)
reset role;
select set_config('request.headers', '{"cf-connecting-ip":"200.1.1.1"}', false);
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000005a1', 'dona@harmonia.com'), ('00000000-0000-0000-0000-0000000005b1', 'dona@outro.com');
create temp table st as select id, (date_trunc('week', now() at time zone 'America/Sao_Paulo')::date + 14) as seg,
  (select min(id) from std_servicos where nome = 'Fisioterapia') as fis, (select min(id) from std_servicos where nome = 'Pilates solo') as solo from std_studios where slug = 'harmonia-do-corpo';
grant select on st to public;
select pg_temp.ok((select not agendamento from std_studios), 'studio: nasce com o link fechado');
set role anon;
select pg_temp.ok((select jsonb_array_length(std_livres('harmonia-do-corpo', fis, seg)) = 0 and std_publico('harmonia-do-corpo') ->> 'aberto' = 'false' from st), 'studio: link fechado não oferece horário');
select pg_temp.erro2($$select * from std_agenda$$, 'permission denied', 'studio: anon não lê a agenda');
select pg_temp.erro2($$select std_agendar('{}')$$, 'permission denied', 'studio: anon não marca direto');
reset role; set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000005a1');
select pg_temp.erro2($$select std_membro_salvar(1, 'dona@harmonia.com', true)$$, 'Somente a equipe Nervia', 'studio: login não se dá acesso');
select pg_temp.ok((select count(*) = 0 from std_studios), 'studio: sem acesso não vê nada');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select std_membro_salvar(id, 'Dona@harmonia.com', true) from st;
select std_studio_salvar('{"slug":"outro-studio","nome":"Outro Studio"}');
select std_membro_salvar((select id from std_studios where slug = 'outro-studio'), 'dona@outro.com', true);
select pg_temp.erro2($$select std_studio_salvar('{"slug":"Outro Studio","nome":"X"}')$$, 'inválido', 'studio: endereço de link inválido');
select pg_temp.ok((select count(*) = 2 from std_studios), 'studio: a equipe Nervia vê todos');
select pg_temp.como('00000000-0000-0000-0000-0000000005a1');
select pg_temp.ok((select count(*) = 1 and min(slug) = 'harmonia-do-corpo' from std_studios) and exists (select 1 from apps where id = 'studio'), 'studio: a Harmonia vê só o studio dela, com o app liberado');
select std_config_salvar(jsonb_build_object('studio_id', id, 'agendamento', true)) from st;
select pg_temp.erro2($$select std_config_salvar(jsonb_build_object('studio_id', (select id from st), 'horarios', '[{"dia":1,"ini":"08:00","fim":"12:00"},{"dia":1,"ini":"11:00","fim":"14:00"}]'::jsonb))$$, 'se cruzam', 'studio: períodos cruzados recusados');
create temp table al as select std_aluno_salvar(jsonb_build_object('studio_id', id, 'nome', ' Ana  Souza ', 'whatsapp', '(21) 99999-0001')) as ana,
  std_aluno_salvar(jsonb_build_object('studio_id', id, 'nome', 'Beto Lima')) as beto from st;
grant select on al to public;
select pg_temp.ok((select nome = 'Ana Souza' and whatsapp = '5521999990001' from std_alunos, al where id = ana), 'studio: aluno com nome e WhatsApp ajustados');
create or replace function pg_temp.ag(al bigint, sv bigint, dia date, hora text, sem int default 1, enc boolean default false) returns jsonb language sql as
$$ select std_agendar(jsonb_build_object('studio_id', (select id from st), 'aluno_id', al, 'servico_id', sv, 'dia', dia, 'hora', hora, 'semanas', sem, 'encaixe', enc)) $$;
select pg_temp.ok((select pg_temp.ag(ana, fis, seg, '09:00', 3) ->> 'marcados' = '3' from al, st), 'studio: repete por 3 semanas');
select pg_temp.erro2($$select pg_temp.ag(beto, fis, seg, '09:00') from al, st$$, 'já ocupado', 'studio: horário individual não aceita dois');
select pg_temp.erro2($$select pg_temp.ag(beto, solo, seg, '09:30') from al, st$$, 'outro atendimento', 'studio: serviço diferente não cruza');
select pg_temp.erro2($$select pg_temp.ag(beto, fis, seg, '19:30') from al, st$$, 'Fora do horário', 'studio: não passa do fim do expediente');
select pg_temp.erro2($$select pg_temp.ag(ana, fis, seg, '09:00', 1, true) from al, st$$, 'já está marcado', 'studio: mesmo aluno não repete nem com encaixe');
select pg_temp.ok((select pg_temp.ag(beto, fis, seg, '09:00', 1, true) ->> 'marcados' = '1' from al, st), 'studio: encaixe marca mesmo ocupado');
select pg_temp.ok((select r ->> 'marcados' = '1' and jsonb_array_length(r -> 'puladas') = 1 from (select pg_temp.ag(beto, solo, seg + 14, '09:00', 2) r from al, st) x), 'studio: semana ocupada é pulada e avisada');
select std_agenda_situacao((select min(a.id) from std_agenda a, al where aluno_id = beto and servico_id = (select fis from st)), 'cancelado');
select pg_temp.erro2($$select std_agenda_situacao((select min(id) from std_agenda where situacao = 'marcado'), 'faltou')$$, 'ainda não aconteceu', 'studio: falta só depois da hora');
select pg_temp.erro2($$select std_remarcar((select min(a.id) from std_agenda a, al where aluno_id = ana), (select seg from st), '21:00')$$, 'Fora do horário', 'studio: remarcar respeita o expediente');
select std_remarcar((select min(a.id) from std_agenda a, al where aluno_id = ana), (select seg from st), '09:30');
select std_remarcar((select min(a.id) from std_agenda a, al where aluno_id = ana), (select seg from st), '09:00');
select std_bloquear(id, seg + time '12:00', seg + time '14:00', 'Almoço') from st;
-- link público
reset role; set role anon;
select pg_temp.ok((select r ? '08:00' and not r ? '09:00' and not r ? '12:00' and not r ? '13:00' and r ? '14:00' and r ? '19:00' and not r ? '20:00' from (select std_livres('harmonia-do-corpo', fis, seg) r from st) x), 'studio: página mostra só os horários livres');
select pg_temp.ok((select std_livres('harmonia-do-corpo', fis, seg + 6) = '[]' and std_livres('harmonia-do-corpo', fis, seg - 21) = '[]' and std_livres('harmonia-do-corpo', fis, seg + 21) = '[]' from st), 'studio: domingo, passado e longe demais não aparecem');
create or replace function pg_temp.pd(sv bigint, dia date, hora text, nome text, zap text, aceite boolean default true) returns jsonb language sql as
$$ select std_pedir(jsonb_build_object('studio', 'harmonia-do-corpo', 'servico', sv, 'dia', dia, 'hora', hora, 'nome', nome, 'whatsapp', zap, 'aceite', aceite)) $$;
select pg_temp.erro2($$select pg_temp.pd(fis, seg, '10:00', 'Carla', '21988880001', false) from st$$, 'autorização', 'studio: pedido exige autorização');
select pg_temp.erro2($$select pg_temp.pd(fis, seg, '10:00', 'Carla', '123') from st$$, 'WhatsApp inválido', 'studio: WhatsApp conferido');
select pg_temp.erro2($$select pg_temp.pd(fis, seg, '09:00', 'Carla', '21988880001') from st$$, 'acabou de ser ocupado', 'studio: horário ocupado recusado no pedido');
select pg_temp.erro2($$select pg_temp.pd(fis, seg, '10:17', 'Carla', '21988880001') from st$$, 'acabou de ser ocupado', 'studio: horário que a página não oferece recusado');
select pg_temp.pd(fis, seg, '10:00', 'Carla Menezes', '21988880001') from st;
select pg_temp.ok((select not std_livres('harmonia-do-corpo', fis, seg) ? '10:00' from st), 'studio: pedido sem resposta segura o horário');
select pg_temp.pd(solo, seg, '15:00', 'Um', '21988880011') from st;
select pg_temp.pd(solo, seg, '15:00', 'Dois', '21988880012') from st;
select pg_temp.ok((select std_livres('harmonia-do-corpo', solo, seg) ? '15:00' and not std_livres('harmonia-do-corpo', fis, seg) ? '15:00' from st), 'studio: turma continua com vaga só para o mesmo serviço');
select pg_temp.pd(solo, seg, '15:00', 'Tres', '21988880013') from st;
select pg_temp.pd(solo, seg, '15:00', 'Quatro', '21988880014') from st;
select pg_temp.ok((select not std_livres('harmonia-do-corpo', solo, seg) ? '15:00' from st), 'studio: turma cheia sai da página');
select pg_temp.pd(fis, seg, '16:00', 'Cinco', '21988880015') from st;
select pg_temp.erro2($$select pg_temp.pd(fis, seg, '17:00', 'Seis', '21988880016') from st$$, 'Muitos pedidos', 'studio: limite por aparelho');
-- outro studio não alcança nada
reset role; set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000005b1');
select pg_temp.ok((select count(*) from std_alunos) + (select count(id) from std_pedidos) + (select count(*) from std_agenda) + (select count(*) from std_servicos) + (select count(*) from std_bloqueios) + (select count(*) from std_horarios) = 0
  and (select min(slug) = 'outro-studio' from std_studios), 'studio: outro studio não vê aluno, pedido nem agenda');
select pg_temp.erro2($$select std_pedido_responder(1, true)$$, 'não tem acesso', 'studio: outro studio não responde pedido');
select pg_temp.erro2($$select std_agenda_situacao(1, 'cancelado')$$, 'não tem acesso', 'studio: outro studio não mexe na agenda');
select pg_temp.erro2($$select std_aluno_salvar(jsonb_build_object('id', (select ana from al), 'nome', 'Hack'))$$, 'não tem acesso', 'studio: outro studio não altera aluno');
select pg_temp.erro2($$select std_config_salvar(jsonb_build_object('studio_id', (select id from st), 'nome', 'Hack'))$$, 'não tem acesso', 'studio: outro studio não altera a configuração');
select pg_temp.erro2($$insert into std_alunos (studio_id, nome) values (1, 'Hack')$$, 'permission denied', 'studio: a tela não grava direto na tabela');
select pg_temp.erro2($$select ip from std_pedidos$$, 'permission denied', 'studio: IP não vai para a tela');
-- resposta
select pg_temp.como('00000000-0000-0000-0000-0000000005a1');
select std_pedido_responder((select id from std_pedidos where nome = 'Carla Menezes'), true, (select seg from st), '11:00');
select pg_temp.ok((select a.inicio = (seg + time '11:00') at time zone 'America/Sao_Paulo' and a.origem = 'site' and l.origem = 'site' from std_agenda a join std_alunos l on l.id = a.aluno_id, st where l.nome = 'Carla Menezes'), 'studio: confirmar em outro horário cria aluno e atendimento');
select pg_temp.erro2($$select std_pedido_responder((select id from std_pedidos where nome = 'Carla Menezes'), false)$$, 'já foi respondido', 'studio: pedido não é respondido duas vezes');
select std_pedido_responder((select id from std_pedidos where nome = 'Quatro'), false);
select std_pedido_responder((select id from std_pedidos where nome = 'Um'), true);
select pg_temp.ok((select std_livres('harmonia-do-corpo', solo, seg) ? '15:00' from st), 'studio: recusar devolve a vaga');
select pg_temp.ok((select std_agenda_situacao(min(a.id), 'cancelado', true) = 3 from std_agenda a, al where aluno_id = ana), 'studio: cancela esta e as seguintes');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select pg_temp.ok((select count(*) > 15 and not bool_or(detalhes::text like '%Carla%' or detalhes::text like '%Ana Souza%') from auditoria where acao like 'studio_%'), 'studio: auditoria sem nome de aluno');
-- prontuário (1.1)
reset role;
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000005a2', 'recepcao@harmonia.com');
set role authenticated;
create or replace function pg_temp.pr(al bigint, tipo text, campos jsonb, ch text, extra jsonb default '{}') returns bigint language sql as
$$ select std_pront_registrar(jsonb_build_object('aluno_id', al, 'tipo', tipo, 'campos', campos, 'dia', '2026-01-05', 'hora', '09:00', 'chave', md5(ch)) || extra) $$;
select std_membro_salvar(id, 'recepcao@harmonia.com', true) from st;
select pg_temp.erro2($$select std_pront_acesso_salvar((select id from st), 'dona@outro.com', true)$$, 'não usa este studio', 'studio pront: responsável tem de ser do studio');
select pg_temp.erro2($$select std_pront_ler((select ana from al))$$, 'não tem acesso ao prontuário', 'studio pront: equipe Nervia não lê, antes de ligar');
select std_pront_acesso_salvar(id, 'dona@harmonia.com', true) from st;
select pg_temp.erro2($$select std_pront_acesso_salvar((select id from st), 'recepcao@harmonia.com', true)$$, 'já tem responsável', 'studio pront: a Nervia só indica a primeira responsável');
select pg_temp.erro2($$select std_pront_acesso_salvar((select id from st), 'dona@harmonia.com', false)$$, 'Só a pessoa responsável', 'studio pront: a Nervia não retira acesso');
select pg_temp.ok((select r ->> 'pode' = 'false' and r ->> 'quem' = 'dona@harmonia.com' and not r ? 'equipe' from st, std_pront_situacao(id) r), 'studio pront: a Nervia vê só quem é a responsável');
select pg_temp.erro2($$select * from std_prontuario$$, 'permission denied', 'studio pront: tabela não se lê direto');
select pg_temp.erro2($$select * from std_pront_acesso$$, 'permission denied', 'studio pront: acessos não se leem direto');
select pg_temp.como('00000000-0000-0000-0000-0000000005a1');
select pg_temp.erro2($$select pg_temp.pr(ana, 'evolucao', '{"texto":"x"}', 'a') from al$$, 'registro profissional', 'studio pront: não escreve sem nome e registro');
select pg_temp.erro2($$select std_pront_meus_dados((select id from st), 'Deborah Teste', 'CREFITO')$$, 'número do registro', 'studio pront: registro sem número recusado');
select std_pront_meus_dados(id, 'Deborah Teste', 'CREFITO-2 00000-F') from st;
select pg_temp.erro2($$select pg_temp.pr(ana, 'avaliacao', '{"plano":"x"}', 'a') from al$$, 'queixa', 'studio pront: avaliação pede a queixa');
select pg_temp.erro2($$select pg_temp.pr(ana, 'evolucao', '{"texto":"x"}', 'a', '{"dia":"2999-01-01"}') from al$$, 'futuro', 'studio pront: atendimento no futuro recusado');
select pg_temp.erro2($$select pg_temp.pr(ana, 'evolucao', jsonb_build_object('texto', repeat('x', 10001)), 'a') from al$$, 'longo demais', 'studio pront: texto longo é recusado, não cortado');
create temp table pr as select pg_temp.pr(ana, 'avaliacao', '{"queixa":"SEGREDO lombar","invasor":"x"}', 'a') as av from al;
grant select on pr to public;
select pg_temp.ok((select pg_temp.pr(ana, 'avaliacao', '{"queixa":"SEGREDO lombar"}', 'a') = av from al, pr), 'studio pront: reenvio não duplica');
select pg_temp.ok((select pg_temp.pr(ana, 'complemento', '{"texto":"SEGREDO complemento"}', 'b', jsonb_build_object('complementa_id', av)) > av from al, pr), 'studio pront: complemento');
select pg_temp.erro2($$select pg_temp.pr(beto, 'complemento', '{"texto":"x"}', 'c', jsonb_build_object('complementa_id', av)) from al, pr$$, 'não encontrado', 'studio pront: complemento só no mesmo aluno');
select pg_temp.ok((select jsonb_array_length(r) = 2 and r -> 0 ->> 'autor_registro' = 'CREFITO-2 00000-F' and not r -> 0 -> 'campos' ? 'invasor' and not r -> 0 ? 'autor_id' from al, std_pront_ler(ana) r), 'studio pront: lê com autor e registro, campo desconhecido fora');
select pg_temp.como('00000000-0000-0000-0000-0000000005a2');
select pg_temp.erro2($$select std_pront_ler(ana) from al$$, 'não tem acesso ao prontuário', 'studio pront: recepção usa a agenda e não lê');
select pg_temp.erro2($$select std_pront_acesso_salvar((select id from st), 'recepcao@harmonia.com', true)$$, 'Só a pessoa responsável', 'studio pront: recepção não se autoriza');
select pg_temp.ok((select count(*) > 0 from std_alunos) and (select r ->> 'pode' = 'false' and not r ? 'quem' and not r ? 'equipe' from st, std_pront_situacao(id) r), 'studio pront: recepção vê os alunos, não o prontuário');
select pg_temp.como('00000000-0000-0000-0000-0000000005a1');
select std_pront_acesso_salvar(id, 'recepcao@harmonia.com', true) from st;
select pg_temp.como('00000000-0000-0000-0000-0000000005a2');
select pg_temp.ok((select jsonb_array_length(std_pront_ler(ana)) = 2 from al), 'studio pront: autorizada pela responsável, lê');
select pg_temp.erro2($$select std_pront_acesso_salvar((select id from st), 'dona@harmonia.com', false)$$, 'Só a pessoa responsável', 'studio pront: autorizada não mexe nos acessos');
select pg_temp.como('00000000-0000-0000-0000-0000000005a1');
select std_pront_acesso_salvar(id, 'recepcao@harmonia.com', false) from st;
select pg_temp.como('00000000-0000-0000-0000-0000000005a2');
select pg_temp.erro2($$select std_pront_ler(ana) from al$$, 'não tem acesso ao prontuário', 'studio pront: retirada, deixa de ler');
select pg_temp.como('00000000-0000-0000-0000-0000000005b1');
select pg_temp.erro2($$select std_pront_ler(ana) from al$$, 'não tem acesso ao prontuário', 'studio pront: outro studio não lê');
select pg_temp.erro2($$select std_pront_situacao(id) from st$$, 'não tem acesso a este studio', 'studio pront: outro studio não vê a situação');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select pg_temp.erro2($$select std_pront_ler(ana) from al$$, 'não tem acesso ao prontuário', 'studio pront: equipe Nervia não lê, depois de ligar');
select pg_temp.ok((select count(*) filter (where acao = 'studio_prontuario_aberto') = 2 and count(*) filter (where acao = 'studio_prontuario_registrado') = 2 and not bool_or(detalhes::text like '%SEGREDO%' or detalhes::text like '%Ana Souza%') from auditoria where acao like 'studio_pront%'), 'studio pront: auditoria de quem abriu e escreveu, sem conteúdo');
reset role;
select pg_temp.erro2($$update std_prontuario set campos = '{}'$$, 'não pode ser alterado', 'studio pront: não altera nem pelo dono do banco');
select pg_temp.erro2($$delete from std_prontuario$$, 'não pode ser alterado nem apagado', 'studio pront: não apaga');
select pg_temp.erro2($$delete from std_studios where slug = 'harmonia-do-corpo'$$, 'std_pront', 'studio pront: studio com prontuário não se apaga');
update perfis set admin = true where user_id = '00000000-0000-0000-0000-0000000005a1';
set role authenticated; select pg_temp.como('00000000-0000-0000-0000-0000000005a1');
select pg_temp.erro2($$select std_pront_ler(ana) from al$$, 'não tem acesso ao prontuário', 'studio pront: responsável marcada como equipe Nervia deixa de ler');
reset role; update perfis set admin = false where user_id = '00000000-0000-0000-0000-0000000005a1';
set role anon;
select pg_temp.erro2($$select std_pront_ler(1)$$, 'permission denied', 'studio pront: anon não chama');
reset role; set role authenticated; select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select std_membro_salvar(id, 'dona@harmonia.com', false) from st;
select pg_temp.como('00000000-0000-0000-0000-0000000005a1');
select pg_temp.ok((select count(*) = 0 from std_alunos) and not exists (select 1 from apps where id = 'studio'), 'studio: acesso retirado = não vê mais nada');
select pg_temp.erro2($$select std_pront_ler(ana) from al$$, 'não tem acesso ao prontuário', 'studio pront: fora do studio, a responsável também não lê');
reset role;
reset request.headers;
reset request.jwt.claim.sub;
-- ---------------------------------------------------------------- NVFidelidade (fid_)
reset role;
select set_config('request.headers', '{"cf-connecting-ip":"200.9.9.9"}', false);
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000006a1', 'gestora@loja.com'), ('00000000-0000-0000-0000-0000000006b1', 'vendedora@loja.com'), ('00000000-0000-0000-0000-0000000006c1', 'gestora@linumteste.com');
create temp table fe as select (select id from fid_empresas where slug = 'teste') as t, (select id from fid_empresas where slug = 'linum') as l;
create temp table fc (k text primary key, cod text, id bigint);
grant all on fe, fc to public;
create or replace function pg_temp.cad(emp text, nome text, zap text, ac boolean default true) returns jsonb language sql as
  $$ select fid_cadastrar(jsonb_build_object('empresa', emp, 'nome', nome, 'whatsapp', zap, 'aceite', ac, 'novidades', true, 'dia', '29', 'mes', '2')) $$;
create or replace function pg_temp.cp(emp bigint, cli bigint, valor numeric, faixa bigint default null, ch uuid default gen_random_uuid(), extra jsonb default '{}') returns jsonb language sql as
  $$ select fid_compra(jsonb_build_object('empresa_id', emp, 'cliente_id', cli, 'valor', valor, 'faixa_id', faixa, 'chave', ch) || extra) $$;
set role anon;
select pg_temp.ok((select r ->> 'aberto' = 'false' and not r ? 'faixas' from fid_publico('linum') r), 'fidelidade: Linum nasce fechada');
select pg_temp.erro2($$select pg_temp.cad('linum', 'Ana', '21999990001')$$, 'fechado', 'fidelidade: cadastro fechado recusa');
select pg_temp.ok((select (r ->> 'boas_vindas')::int = 20 and jsonb_array_length(r -> 'faixas') = 3 and r -> 'faixas' -> 0 ->> 'texto' = '5% de desconto' from fid_publico('TESTE') r), 'fidelidade: página pública mostra as regras');
select pg_temp.erro2($$select * from fid_clientes$$, 'permission denied', 'fidelidade: anon não lê clientes');
select pg_temp.erro2($$select fid_buscar(1, 'ana')$$, 'permission denied', 'fidelidade: anon não busca');
select pg_temp.erro2($$select _fid_rotina()$$, 'permission denied', 'fidelidade: rotina não é pública');
select pg_temp.erro2($$select pg_temp.cad('teste', 'Ana', '21999990001', false)$$, 'Marque que você aceita', 'fidelidade: sem aceite não cadastra');
select pg_temp.erro2($$select pg_temp.cad('teste', 'Ana', '9999')$$, 'WhatsApp inválido', 'fidelidade: telefone inválido');
insert into fc (k, cod) select 'ana', pg_temp.cad('teste', ' Ana   Souza ', '(21) 99999-0001') ->> 'codigo';
select pg_temp.ok((select (r ->> 'saldo')::int = 20 and r ->> 'nome' = 'Ana Souza' and length(r ->> 'cartao') = 8 and (r -> 'vence' ->> 'pontos')::int = 20 and not r::text ~ '5521999990001' from fc, fid_cartao(cod) r where k = 'ana'), 'fidelidade: cadastro ganha 20 pontos; cartão abre pelo link, sem o telefone');
select pg_temp.ok((select r = '{"ja": true}' from pg_temp.cad('teste', 'Outra', '5521999990001') r), 'fidelidade: mesmo WhatsApp não ganha de novo nem abre o cartão dos outros');
select pg_temp.ok(fid_cartao('x') is null and fid_cartao(null) is null, 'fidelidade: link errado não abre nada');
select fid_novidades(cod, false) from fc where k = 'ana';
select pg_temp.ok((select r ->> 'novidades' = 'false' from fc, fid_cartao(cod) r where k = 'ana'), 'fidelidade: cliente desliga as novidades');
reset role;
update fc set id = (select id from fid_clientes where codigo = cod);
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000006a1');
select pg_temp.ok(fid_empresas_ler() = '[]', 'fidelidade: login sem papel não vê empresa');
select pg_temp.erro2($$select fid_membro_salvar(t, 'gestora@loja.com', 'gestor') from fe$$, 'Somente a equipe Nervia', 'fidelidade: login não se dá acesso');
select pg_temp.erro2($$select fid_cliente(t, 1) from fe$$, 'não tem acesso', 'fidelidade: sem papel não abre cartão');
select pg_temp.como('00000000-0000-0000-0000-00000000000a');
select fid_membro_salvar(t, 'Gestora@loja.com', 'gestor'), fid_membro_salvar(t, 'vendedora@loja.com', 'atendente'), fid_membro_salvar(l, 'gestora@linumteste.com', 'gestor') from fe;
select pg_temp.ok((select count(*) = 3 from app_acessos where app_id = 'fidelidade') and jsonb_array_length(fid_empresas_ler()) = 2, 'fidelidade: dar papel libera o app; a equipe Nervia vê todas');
select pg_temp.erro2($$select fid_empresa_salvar('{"slug":"Loja X","nome":"X"}')$$, 'inválido', 'fidelidade: endereço de link inválido');
select pg_temp.como('00000000-0000-0000-0000-0000000006c1');
select pg_temp.ok((select jsonb_array_length(r) = 1 and r -> 0 ->> 'slug' = 'linum' and r -> 0 ->> 'papel' = 'gestor' from fid_empresas_ler() r), 'fidelidade: gestora vê só a empresa dela');
select pg_temp.erro2($$select fid_cliente(t, id) from fe, fc$$, 'não tem acesso', 'fidelidade: outra empresa não abre o cartão');
select pg_temp.erro2($$select fid_cliente(l, id) from fe, fc$$, 'não encontrado', 'fidelidade: cartão de outra empresa não aparece na minha');
select pg_temp.erro2($$select pg_temp.cp(l, id, 10) from fe, fc$$, 'não encontrado', 'fidelidade: não lança compra em cartão de outra empresa');
select pg_temp.erro2($$select fid_ajustar(id, 50, 'quero pontos') from fc$$, 'não tem acesso', 'fidelidade: não ajusta cliente de outra empresa');
select pg_temp.erro2($$select fid_config_salvar(jsonb_build_object('empresa_id', l, 'aberto', true)) from fe$$, 'pelo menos um desconto', 'fidelidade: abrir exige desconto cadastrado');
select fid_faixa_salvar(jsonb_build_object('empresa_id', l, 'pontos', 300, 'tipo', 'valor', 'desconto', 50, 'compra_minima', 200)) from fe;
select fid_config_salvar(jsonb_build_object('empresa_id', l, 'aberto', true, 'pontos_por_real', 0.5, 'whatsapp', '(21) 98888-7777', 'validade_meses', null)) from fe;
select pg_temp.ok((select r ->> 'aberto' = 'true' and (r ->> 'pontos_por_real')::numeric = 0.5 and r ->> 'whatsapp' = '5521988887777' and r -> 'faixas' -> 0 ->> 'texto' = 'R$ 50,00 de desconto' from fid_publico('linum') r), 'fidelidade: a empresa define pontos por real e desconto');
select pg_temp.erro2($$select fid_faixa_salvar(jsonb_build_object('id', (e -> 'faixas' -> 0 ->> 'id')::bigint, 'pontos', 300, 'tipo', 'valor', 'desconto', 50, 'ativo', false)) from jsonb_array_elements(fid_empresas_ler()) e$$, 'mantenha pelo menos um', 'fidelidade: aberto não fica sem desconto');
-- vendedora
select pg_temp.como('00000000-0000-0000-0000-0000000006b1');
select pg_temp.erro2($$select fid_config_salvar(jsonb_build_object('empresa_id', t, 'pontos_por_real', 9)) from fe$$, 'Somente o gestor', 'fidelidade: atendente não muda as regras');
select pg_temp.erro2($$select fid_clientes_ler(t) from fe$$, 'Somente o gestor', 'fidelidade: atendente não baixa a lista de clientes');
select pg_temp.erro2($$select fid_ajustar(id, 500, 'presente') from fc$$, 'Somente o gestor', 'fidelidade: atendente não dá pontos à mão');
select pg_temp.ok((select jsonb_array_length(fid_buscar(t, 'ÁNA')) = 1 and jsonb_array_length(fid_buscar(t, '0001')) = 1 and jsonb_array_length(fid_buscar(t, 'an')) = 0 and jsonb_array_length(fid_recentes(t)) = 1 from fe), 'fidelidade: busca por nome sem acento e por telefone; recém-cadastrados');
select pg_temp.ok((select r ->> 'saldo' = '219' and r ->> 'ganhos' = '199' from fe, fc, pg_temp.cp(t, id, 199.90, null, '00000000-0000-0000-0000-0000000000c1') r), 'fidelidade: compra dá pontos inteiros por real');
select pg_temp.ok((select r ->> 'saldo' = '219' from fe, fc, pg_temp.cp(t, id, 199.90, null, '00000000-0000-0000-0000-0000000000c1') r), 'fidelidade: reenvio não lança duas vezes');
create temp table ff as select (f ->> 'id')::bigint id, (f ->> 'pontos')::int p from fe, jsonb_array_elements(fid_empresas_ler()) e, jsonb_array_elements(e -> 'faixas') f;
select pg_temp.erro2($$select pg_temp.cp(t, fc.id, 100, ff.id) from fe, fc, ff where p = 500$$, 'Faltam pontos', 'fidelidade: desconto exige a pontuação');
select pg_temp.erro2($$select pg_temp.cp(t, fc.id, 0) from fe, fc$$, 'Informe o valor', 'fidelidade: valor zero recusado');
select pg_temp.erro2($$select pg_temp.cp(t, fc.id, 100, ff.id, gen_random_uuid(), '{"pago":90}') from fe, fc, ff where p = 200$$, 'regras do cartão mudaram', 'fidelidade: valor diferente do mostrado é recusado');
select pg_temp.ok((select r ->> 'pago' = '95.00' and r ->> 'usados' = '200' and r ->> 'ganhos' = '95' and r ->> 'saldo' = '114' from fe, fc, ff, pg_temp.cp(t, fc.id, 100, ff.id, '00000000-0000-0000-0000-0000000000c2', '{"pago":95,"ganhos":95}') r where p = 200), 'fidelidade: desconto gasta os pontos e a compra paga gera novos');
select pg_temp.erro2($$select fid_compra_cancelar((fid_cliente(t, id) -> 'compras' -> 0 ->> 'id')::bigint, 'x') from fe, fc$$, 'motivo', 'fidelidade: cancelar exige motivo');
select pg_temp.ok((select fid_compra_cancelar((fid_cliente(t, id) -> 'compras' -> 0 ->> 'id')::bigint, 'cliente devolveu') = 219 from fe, fc), 'fidelidade: cancelar devolve os pontos usados e tira os ganhos');
select pg_temp.erro2($$select fid_compra_cancelar((fid_cliente(t, id) -> 'compras' -> 0 ->> 'id')::bigint, 'de novo sim') from fe, fc$$, 'já foi cancelada', 'fidelidade: não cancela duas vezes');
reset role;
update fid_compras set criado_em = now() - interval '2 days' where chave = '00000000-0000-0000-0000-0000000000c1';
select pg_temp.erro2($$update fid_movimentos set pontos = 9999$$, 'não pode ser alterado', 'fidelidade: extrato não muda');
select pg_temp.erro2($$delete from fid_movimentos$$, 'não pode ser alterado', 'fidelidade: extrato não se apaga');
set role authenticated;
select pg_temp.erro2($$select fid_compra_cancelar(k.id, 'dia errado') from (select (x ->> 'id')::bigint id from fe, fc, jsonb_array_elements(fid_cliente(t, fc.id) -> 'compras') x where x ->> 'cancelada' = 'false') k$$, 'só as compras que lançou hoje', 'fidelidade: atendente não cancela compra de outro dia');
-- gestora
select pg_temp.como('00000000-0000-0000-0000-0000000006a1');
select pg_temp.erro2($$select fid_ajustar(id, -500, 'correção de teste') from fc$$, 'só 219 pontos', 'fidelidade: ajuste não deixa negativo');
select pg_temp.ok((select fid_ajustar(id, 81, 'correção de teste') = 300 from fc), 'fidelidade: gestora ajusta com motivo');
select pg_temp.ok((select (r ->> 'total')::int = 1 and r -> 'clientes' -> 0 ->> 'compras' = '1' and r -> 'clientes' -> 0 ->> 'gasto' = '199.90' from fe, fid_clientes_ler(t, 'desconto', 'souza') r)
  and (select fid_clientes_ler(t, 'sumidos') ->> 'total' = '0' from fe), 'fidelidade: lista de clientes com filtro e busca');
select pg_temp.ok((select r ->> 'compras' = '1' and r ->> 'clientes' = '1' and r ->> 'pontos_abertos' = '300' and r -> 'equipe' -> 0 ->> 'compras' = '1' from (select (now() at time zone 'America/Sao_Paulo')::date as dh) h, fe, fid_resumo(t, dh - 5, dh) r), 'fidelidade: resumo sem a compra cancelada');
-- validade: o uso consome primeiro o que vence antes; mudar a validade não mexe no que já foi ganho
reset role;
alter table fid_movimentos disable trigger fid_mov_fixo;
update fid_movimentos set vence_em = (now() at time zone 'America/Sao_Paulo')::date - 1 where tipo = 'boas_vindas' or (tipo = 'compra' and pontos = 199);
alter table fid_movimentos enable trigger fid_mov_fixo;
set role authenticated;
select pg_temp.como('00000000-0000-0000-0000-0000000006a1');
select pg_temp.ok((select r ->> 'saldo' = '81' and r -> 'extrato' -> 0 ->> 'tipo' = 'vencimento' and r -> 'extrato' -> 0 ->> 'pontos' = '-219' from fe, fc, fid_cliente(t, id) r), 'fidelidade: pontos vencidos saem do saldo ao abrir o cartão');
select pg_temp.ok((select fid_cliente(t, id) ->> 'saldo' = '81' from fe, fc), 'fidelidade: vencimento não se repete');
select pg_temp.erro2($$select fid_compra_cancelar(k.id, 'depois de vencer') from (select (x ->> 'id')::bigint id from fe, fc, jsonb_array_elements(fid_cliente(t, fc.id) -> 'compras') x where x ->> 'cancelada' = 'false') k$$, 'já venceram', 'fidelidade: compra com pontos vencidos não se cancela');
select fid_config_salvar(jsonb_build_object('empresa_id', t, 'validade_meses', 1, 'gasta_pontos', false, 'pontos_por_real', 2)) from fe;
select pg_temp.ok((select (r -> 'vence' ->> 'em')::date > now() + interval '11 months' from fe, fc, fid_cliente(t, id) r), 'fidelidade: pontos já ganhos mantêm a validade antiga');
-- desconto por faixa (sem gastar)
select pg_temp.cp(t, id, 200) from fe, fc;
select pg_temp.ok((select r ->> 'saldo' = '671' and r ->> 'usados' = '0' and r ->> 'desconto' = '5.00' from fe, fc, ff, pg_temp.cp(t, fc.id, 100, ff.id) r where p = 200), 'fidelidade: modo faixa dá o desconto sem gastar os pontos');
select pg_temp.ok((select (r -> 'vence' ->> 'em')::date < now() + interval '2 months' and (r -> 'vence' ->> 'pontos')::int = 590 from fe, fc, fid_cliente(t, id) r), 'fidelidade: pontos novos com a validade nova vencem antes');
-- cadastro pela equipe, edição, link novo e exclusão dos dados
select pg_temp.erro2($$select fid_cliente_salvar(jsonb_build_object('empresa_id', t, 'nome', 'Bia', 'whatsapp', '21999990002')) from fe$$, 'aceitou participar', 'fidelidade: cadastro pela equipe exige o aceite');
insert into fc (k, id) select 'bia', fid_cliente_salvar(jsonb_build_object('empresa_id', t, 'nome', 'Bia', 'whatsapp', '21999990002', 'aceite', true)) from fe;
select pg_temp.erro2($$select fid_cliente_salvar(jsonb_build_object('empresa_id', t, 'id', id, 'nome', 'Bia', 'whatsapp', '21999990001')) from fe, fc where k = 'bia'$$, 'Já existe um cartão', 'fidelidade: dois cartões com o mesmo WhatsApp não');
select pg_temp.erro2($$select fid_cliente_salvar(jsonb_build_object('empresa_id', t, 'id', id, 'nome', 'Bia', 'whatsapp', '21999990002', 'dia', '31', 'mes', '4')) from fe, fc where k = 'bia'$$, 'Aniversário inválido', 'fidelidade: aniversário impossível recusado');
select fid_cliente_link_novo(id) from fc where k = 'ana';
select fid_cliente_excluir(id) from fc where k = 'ana';
select pg_temp.ok((select fid_cartao(cod) is null and (fid_clientes_ler(t) ->> 'total') = '1' from fe, fc where k = 'ana'), 'fidelidade: excluir invalida o link e tira da lista');
reset role;
select pg_temp.ok((select nome = 'Cliente excluído' and whatsapp is null and nasc_dia is null and ip is null and saldo = 0 from fid_clientes join fc using (id) where k = 'ana') and (select bool_and(c.saldo = coalesce(s.p, 0)) from fid_clientes c left join (select cliente_id, sum(pontos) p from fid_movimentos group by 1) s on s.cliente_id = c.id), 'fidelidade: dados apagados; saldo sempre igual à soma do extrato');
select pg_temp.ok((select count(*) > 10 and bool_and(detalhes::text !~* 'souza|99999000') from auditoria where acao like 'fidelidade_%'), 'fidelidade: auditoria sem nome nem telefone do cliente');
update fid_clientes set ip = '1.1.1.1', criado_em = now() - interval '100 days' where whatsapp is not null;
select _fid_rotina();
select pg_temp.ok((select bool_and(ip is null) from fid_clientes), 'fidelidade: IP do cadastro apagado depois de 90 dias');
select fid_empresa_salvar(jsonb_build_object('id', t, 'ativo', false)) from fe, pg_temp.como('00000000-0000-0000-0000-00000000000a');
select pg_temp.ok(fid_publico('teste') is null, 'fidelidade: empresa desativada sai do ar');
reset request.headers;
reset request.jwt.claim.sub;
\echo 'TODOS OS TESTES SQL OK'

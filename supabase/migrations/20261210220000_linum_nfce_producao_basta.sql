-- Sistema Linum 3.0 (pergunta do Marco em 10/12/2026, venda com NFC-e válida pela Gávea ainda mostrava "Emitir por"):
-- venda com NFC-e AUTORIZADA EM PRODUÇÃO (por qualquer emitente) não emite mais nada, nem nota de teste,
-- até essa nota ser cancelada. Antes a regra era só por ambiente: a nota de produção já bloqueava outra de
-- produção, mas a venda ainda aceitava nota de teste (sem valor fiscal, só confundia).

do $$
declare d text := pg_get_functiondef('public._lin_nfce_preparar(uuid, bigint, text, text, text, smallint)'::regprocedure);
        velho text := $t$  if exists (select 1 from public.lin_nfce where venda_id = v.id and ambiente = c.ambiente and situacao = 'autorizada') then$t$;
        novo  text := $t$  if exists (select 1 from public.lin_nfce where venda_id = v.id and ambiente = 1 and situacao = 'autorizada') then
    raise exception 'Esta venda já tem NFC-e válida (produção): para emitir outra, cancele essa antes';
  end if;
  if exists (select 1 from public.lin_nfce where venda_id = v.id and ambiente = c.ambiente and situacao = 'autorizada') then$t$;
begin
  if (length(d) - length(replace(d, velho, ''))) / length(velho) <> 1 then
    raise exception '_lin_nfce_preparar não tem exatamente uma conferência de nota autorizada esperada: migração interrompida';
  end if;
  execute replace(d, velho, novo);
end $$;
revoke execute on function public._lin_nfce_preparar(uuid, bigint, text, text, text, smallint) from public, anon, authenticated;

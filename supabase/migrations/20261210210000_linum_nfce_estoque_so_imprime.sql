-- Sistema Linum 2.99 (correção do Marco em 10/12/2026: "ela só pode emitir as NF já geradas" = imprimir).
-- O Estoque NÃO emite nota: só vê todas as notas e imprime (térmica/DANFE) e baixa o XML.
-- Desfaz a parte de emissão da 2.98; a leitura (RLS de lin_nfce/lin_nfce_config) e o resumo lin_nfce_venda continuam.

do $$
declare d text := pg_get_functiondef('public._lin_nfce_preparar(uuid, bigint, text, text, text, smallint)'::regprocedure);
        velho text := $t$if p_user is null or not (public.lin_eh_dono() or public.lin_controla_estoque()) then raise exception 'Somente o Dono ou o Estoque emitem a nota fiscal'; end if;$t$;
        novo  text := $t$if p_user is null or not public.lin_eh_dono() then raise exception 'Somente o Dono emite a nota fiscal'; end if;$t$;
begin
  if (length(d) - length(replace(d, velho, ''))) / length(velho) <> 1 then
    raise exception '_lin_nfce_preparar não tem exatamente uma linha de permissão esperada: migração interrompida';
  end if;
  execute replace(d, velho, novo);
end $$;
revoke execute on function public._lin_nfce_preparar(uuid, bigint, text, text, text, smallint) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('public._lin_nfce_ler(uuid, bigint, smallint)'::regprocedure);
        velho text := $t$if p_user is null or not (eh_dono or public.lin_controla_estoque()) then raise exception 'Somente o Dono ou o Estoque mexem na nota fiscal'; end if;$t$;
        novo  text := $t$if p_user is null or not eh_dono then raise exception 'Somente o Dono mexe na nota fiscal'; end if;$t$;
begin
  if (length(d) - length(replace(d, velho, ''))) / length(velho) <> 1 then
    raise exception '_lin_nfce_ler não tem exatamente uma linha de permissão esperada: migração interrompida';
  end if;
  execute replace(d, velho, novo);
end $$;
revoke execute on function public._lin_nfce_ler(uuid, bigint, smallint) from public, anon, authenticated;

-- Sistema Linum 3.21 (pedido do Marco em 15/12/2026): a Beatriz (papel Estoque) dá apoio digitando as vendas
-- das vendedoras e precisa escolher quem vendeu (como o Dono já faz).
--   * lin_venda_registrar: o papel Estoque também registra em nome de outra pessoa da equipe (a comissão continua
--     sendo de quem vendeu; o limite de 7 dias para trás continua valendo para o Estoque). Só a linha da regra muda:
--     o bloco abaixo troca o texto dela na função que está no banco e confere que ela aparece uma vez só.
--   * lin_vendas_ler: quem digitou a venda (criado_por) também a vê, para abrir a boleta e imprimir o extrato depois.
--     Valores e comissão das outras vendas continuam fora.
do $$
declare d text; velho text := 'if v_vend <> auth.uid() and coalesce(current_setting(''lin.cond_vendedora'', true), '''') <> v_vend::text then';
        novo text := 'if v_vend <> auth.uid() and not public.lin_controla_estoque() and coalesce(current_setting(''lin.cond_vendedora'', true), '''') <> v_vend::text then';
begin
  select pg_get_functiondef('public.lin_venda_registrar(jsonb)'::regprocedure) into d;
  if (length(d) - length(replace(d, velho, ''))) / length(velho) <> 1 then
    raise exception 'lin_venda_registrar: a regra de quem registra não foi encontrada uma vez só';
  end if;
  execute replace(d, velho, novo);
end $$;

alter policy lin_vendas_ler on public.lin_vendas
  using ((select public.lin_eh_dono())
         or ((select public.lin_vende()) and (vendedora_id = (select auth.uid()) or criado_por = (select auth.uid()))));

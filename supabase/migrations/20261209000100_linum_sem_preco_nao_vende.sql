-- Sistema Linum 2.82 — PEÇA SEM PREÇO DE VENDA NÃO VENDE (pedido do Marco em 08/12/2026, depois da compra dos colares da
-- NF-e 12822912, cadastrados com preço R$ 0 até a Gorette definir): "peça com valor zero não pode entrar na escolha de venda,
-- para não correr o risco de vender com zero ou a vendedora colocar um valor que não deve ser colocado".
-- A regra fica no banco, por gatilho nas linhas novas (nada existente muda; as funções de venda, troca e malinha não foram
-- reescritas): preço de venda da peça = o da variação (peça especial com preço próprio) ou, sem ele, o do produto.
--   * lin_venda_itens: venda (também a que vem da malinha/reserva) com peça de preço de tabela zero é recusada;
--   * lin_troca_itens tipo 'nova': peça levada na troca, idem;
--   * lin_cond_itens: malinha/reserva com peça sem preço, idem (ela viraria venda depois).
-- Brinde, transferência, beneficiamento e ajustes de estoque continuam aceitando a peça (não é venda).

create or replace function public._lin_preco_catalogo(p_variante uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(v.preco_venda, p.preco_venda, 0) from public.lin_variantes v join public.lin_produtos p on p.id = v.produto_id where v.id = p_variante
$$;
revoke execute on function public._lin_preco_catalogo(uuid) from public, anon, authenticated;

create or replace function public._lin_sem_preco_nao_vende() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_preco numeric; j jsonb := to_jsonb(new);   -- jsonb: cada tabela tem colunas diferentes
begin
  if TG_TABLE_NAME = 'lin_troca_itens' and (j ->> 'tipo') is distinct from 'nova' then return new; end if;
  if new.variante_id is null then return new; end if;   -- troca de compra antiga: peça digitada, sem cadastro
  v_preco := case when TG_TABLE_NAME = 'lin_venda_itens' then (j ->> 'preco_tabela')::numeric else public._lin_preco_catalogo(new.variante_id) end;
  if coalesce(v_preco, 0) <= 0 then
    raise exception 'A peça % % — % está sem preço de venda: não pode ser vendida. Peça à Dona para cadastrar o preço.',
      coalesce(new.referencia, ''), coalesce(new.descricao, ''), concat_ws(' ', new.cor, new.tamanho, nullif(new.edicao, ''));
  end if;
  return new;
end $$;
revoke execute on function public._lin_sem_preco_nao_vende() from public, anon, authenticated;

drop trigger if exists lin_venda_itens_sem_preco on public.lin_venda_itens;
create trigger lin_venda_itens_sem_preco before insert on public.lin_venda_itens
  for each row execute function public._lin_sem_preco_nao_vende();
drop trigger if exists lin_troca_itens_sem_preco on public.lin_troca_itens;
create trigger lin_troca_itens_sem_preco before insert on public.lin_troca_itens
  for each row execute function public._lin_sem_preco_nao_vende();
drop trigger if exists lin_cond_itens_sem_preco on public.lin_cond_itens;
create trigger lin_cond_itens_sem_preco before insert on public.lin_cond_itens
  for each row execute function public._lin_sem_preco_nao_vende();

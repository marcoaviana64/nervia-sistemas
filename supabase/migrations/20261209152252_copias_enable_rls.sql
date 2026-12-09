-- Aplicada direto no banco em 09/12/2026 (pedido do Marco: o Supabase acusava RLS desligado nas tabelas de cópia).
-- Sem políticas: anon e authenticated não leem nem alteram nada; a rotina lin_copia_fazer (security definer, dona
-- postgres) e o SQL da equipe continuam funcionando. Arquivo criado para o histórico do repositório bater com o banco.
-- Algumas dessas tabelas foram criadas à mão pelo SQL (cargas): só liga o RLS nas que existem.
do $$
declare t text;
begin
  foreach t in array array['lin_copias','lin_dados','lin_status','ger_carga_tmp','lin_planilha_20261114','lin_preenchimento_20261114','linum_produtos_antigo'] loop
    if to_regclass('copias.' || t) is not null then
      execute format('alter table copias.%I enable row level security', t);
    end if;
  end loop;
end $$;

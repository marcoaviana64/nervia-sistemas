-- Mídia Indoor 2.11 (app da TV 1.15): rodapé por cima do vídeo (pedido do Marco em 11/12/2026, a partir do totem de
-- outra empresa no Multicenter Itaipu: hora à esquerda, nome do local no meio, marca do fornecedor à direita).
-- Decisões do Marco: faixa fina, escura e semitransparente POR CIMA do vídeo; 1ª versão = hora + texto + marca Nervia
-- (dólar e clima depois); a marca pode ser retirada — só pela equipe Nervia.
-- Colunas novas com padrão = comportamento de antes (rodapé desligado).

alter table public.mi_telas add column if not exists rodape_ligado boolean not null default false;
alter table public.mi_telas add column if not exists rodape_texto text not null default '' check (char_length(rodape_texto) <= 60);
alter table public.mi_telas add column if not exists rodape_marca boolean not null default true;
grant select (rodape_ligado, rodape_texto, rodape_marca) on public.mi_telas to authenticated;

-- Liga/desliga e o texto: quem vê a conta (cliente ou Nervia). Tirar a marca Nervia: só a equipe Nervia.
create or replace function public.mi_tela_rodape(p_tela uuid, p_ligado boolean, p_texto text, p_marca boolean) returns void
language plpgsql security definer set search_path = public as $$
declare t record; v_texto text := btrim(regexp_replace(coalesce(p_texto, ''), '\s+', ' ', 'g'));
begin
  select * into t from public.mi_telas where id = p_tela;
  if not found or not public.mi_pode_ver(t.conta_id) then raise exception 'TV não encontrada.'; end if;
  if p_ligado is null or p_marca is null then raise exception 'Informe se o rodapé fica ligado e se mostra a marca.'; end if;
  if char_length(v_texto) > 60 then raise exception 'O texto do rodapé tem no máximo 60 caracteres.'; end if;
  if v_texto ~ '[[:cntrl:]]' then raise exception 'O texto do rodapé tem caracteres inválidos.'; end if;
  if t.rodape_marca and not p_marca and not public.eh_admin() then
    raise exception 'Somente a equipe Nervia retira a marca do rodapé. Fale com a Nervia.';
  end if;
  if p_ligado = t.rodape_ligado and v_texto = t.rodape_texto and p_marca = t.rodape_marca then return; end if;
  update public.mi_telas set rodape_ligado = p_ligado, rodape_texto = v_texto, rodape_marca = p_marca where id = p_tela;
  perform public.auditar('midia_rodape_alterado', null, jsonb_build_object('conta', (select nome from public.mi_contas where id = t.conta_id),
    'conta_id', t.conta_id, 'tela', t.nome, 'tela_id', p_tela,
    'antes', jsonb_build_object('ligado', t.rodape_ligado, 'texto', t.rodape_texto, 'marca', t.rodape_marca),
    'depois', jsonb_build_object('ligado', p_ligado, 'texto', v_texto, 'marca', p_marca)));
end $$;
revoke execute on function public.mi_tela_rodape(uuid, boolean, text, boolean) from public, anon;
grant execute on function public.mi_tela_rodape(uuid, boolean, text, boolean) to authenticated;

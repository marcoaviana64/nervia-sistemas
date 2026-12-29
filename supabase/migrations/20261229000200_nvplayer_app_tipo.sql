-- NVPlayer: marcar no painel se o aparelho é o app da TV (NVPlayer) ou o do celular (NVPlayer Lite).
-- Pedido do Marco em 29/12/2026 ("preciso autorizar o uso do app lite também; vi um aparelho que não sei quem é"):
-- a licença já é a mesma dos dois apps (nv_aparelhos.codigo/valida_ate/isento/em_teste), mas o painel não mostrava
-- QUAL app era cada aparelho. O Lite já manda lista.app = "lite" em nv_sinal (CelularActivity.infoUso); o da TV não
-- manda nada. Agora nv_sinal guarda isso em nv_aparelhos.app ('lite' | 'tv') e o painel mostra a etiqueta.
-- Coluna nova com valor padrão que mantém o comportamento (preenchida pela versão nos aparelhos que já existem).

alter table public.nv_aparelhos add column app text;

-- Aparelhos que já existem: o Lite começou na versão 1.x; o da TV sempre foi 2.x. Marca pela versão informada.
update public.nv_aparelhos set app = case when versao_app ~ '^1\.' then 'lite' else 'tv' end;

-- nv_sinal recriada igual à da migração 20261127000200 + grava nv_aparelhos.app a cada resumo
-- (o Lite manda lista.app = "lite"; o da TV não manda → 'tv'). Resposta inalterada.
create or replace function public.nv_sinal(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_id uuid;
  v_ap public.nv_aparelhos;
  v_h jsonb := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  l jsonb := coalesce(p -> 'lista', '{}'::jsonb);
  a jsonb := p -> 'assistindo';
  r jsonb := coalesce(p -> 'rede', '{}'::jsonb);
  s jsonb;
  v_s int; v_dia date; v_tipo text; v_nome text;
  n int := 0;
  f_txt text;
  v_trial int;
begin
  if p is null or jsonb_typeof(p) <> 'object' or length(p::text) > 60000 then return jsonb_build_object('ok', false); end if;
  begin v_id := (p ->> 'id')::uuid; exception when others then return jsonb_build_object('ok', false); end;
  if v_id is null then return jsonb_build_object('ok', false); end if;

  select * into v_ap from public.nv_aparelhos where id = v_id for update;
  if found then
    -- no máximo 1 resumo a cada 20 s por aparelho; mesmo cedo, devolve a licença (o app só avisa, não bloqueia)
    if v_ap.ultimo_sinal > now() - interval '20 seconds' then
      return jsonb_build_object('ok', false, 'cedo', true, 'codigo', v_ap.codigo,
        'licenca', jsonb_build_object('isento', v_ap.isento, 'em_teste', v_ap.em_teste,
          'valida_ate', v_ap.valida_ate, 'vencida', (not v_ap.isento and (v_ap.valida_ate is null or v_hoje > v_ap.valida_ate)),
          'dias', case when v_ap.valida_ate is not null then v_ap.valida_ate - v_hoje end));
    end if;
  else
    -- trava contra lixo: no máximo 300 aparelhos
    if (select count(*) from public.nv_aparelhos) >= 300 then return jsonb_build_object('ok', false); end if;
    v_trial := coalesce((select trial_dias from public.nv_config where id = 1), 7);
    insert into public.nv_aparelhos (id, codigo, em_teste, valida_ate)
      values (v_id, public._nv_codigo(), v_trial > 0, case when v_trial > 0 then v_hoje - 1 + v_trial else v_hoje - 1 end);
  end if;

  update public.nv_aparelhos set
    modelo = left(p ->> 'modelo', 80),
    android = left(p ->> 'android', 20),
    versao_app = left(p ->> 'versao', 20),
    versao_codigo = case when (p ->> 'codigo') ~ '^\d{1,6}$' then (p ->> 'codigo')::int end,
    app = case when l ->> 'app' = 'lite' then 'lite' else 'tv' end,
    ip = left(coalesce(v_h ->> 'cf-connecting-ip', v_h ->> 'x-real-ip', nullif(trim(split_part(v_h ->> 'x-forwarded-for', ',', 1)), '')), 60),
    pais = left(v_h ->> 'cf-ipcountry', 4),
    lista_tipo = left(l ->> 'tipo', 10),
    lista_servidor = left(l ->> 'servidor', 120),
    lista_usuario = left(l ->> 'usuario', 60),
    lista_status = left(l ->> 'status', 30),
    lista_validade = case when (l ->> 'validade') ~ '^\d{10,14}$' then to_timestamp((l ->> 'validade')::bigint / 1000.0) end,
    lista_telas = left(l ->> 'telas', 10),
    lista_telas_uso = left(l ->> 'telas_uso', 10),
    canais = case when (l ->> 'canais') ~ '^\d{1,7}$' then (l ->> 'canais')::int end,
    filmes = case when (l ->> 'filmes') ~ '^\d{1,7}$' then (l ->> 'filmes')::int end,
    series = case when (l ->> 'series') ~ '^\d{1,7}$' then (l ->> 'series')::int end,
    assistindo = case when jsonb_typeof(a) = 'object' then left(a ->> 'nome', 120) end,
    assistindo_tipo = case when jsonb_typeof(a) = 'object' then left(a ->> 'tipo', 10) end,
    assistindo_grupo = case when jsonb_typeof(a) = 'object' then left(a ->> 'grupo', 80) end,
    assistindo_desde = case when jsonb_typeof(a) = 'object' and (a ->> 'desde') ~ '^\d{10,14}$'
                            then to_timestamp((a ->> 'desde')::bigint / 1000.0) end,
    rede_dns = left(r ->> 'dns', 30),
    rede_bloqueio = case when jsonb_typeof(r -> 'bloqueio') = 'boolean' then (r ->> 'bloqueio')::boolean end,
    rede_servidor_ip = left(r ->> 'ip', 60),
    problemas = coalesce((select jsonb_agg(left(x, 160)) from (
                   select jsonb_array_elements_text(p -> 'problemas') x limit 12) t
                 where jsonb_typeof(p -> 'problemas') = 'array'), problemas),
    ultimo_sinal = now(),
    sinais = sinais + 1
  where id = v_id
  returning * into v_ap;

  if jsonb_typeof(p -> 'sessoes') = 'array' then
    for s in select * from jsonb_array_elements(p -> 'sessoes') limit 300 loop
      begin
        v_dia := (s ->> 'dia')::date;
        v_s := (s ->> 's')::int;
      exception when others then continue;
      end;
      v_tipo := s ->> 'tipo';
      v_nome := left(trim(coalesce(s ->> 'nome', '')), 120);
      if v_tipo not in ('vivo', 'filme', 'serie') or v_nome = '' or v_s is null or v_s < 1 or v_s > 86400
         or v_dia is null or v_dia > v_hoje or v_dia < v_hoje - 7 then continue; end if;
      insert into public.nv_assistido as x (aparelho_id, dia, tipo, nome, grupo, segundos, vezes)
      values (v_id, v_dia, v_tipo, v_nome, left(coalesce(s ->> 'grupo', ''), 80), v_s,
              greatest(1, least(coalesce(case when (s ->> 'vezes') ~ '^\d{1,4}$' then (s ->> 'vezes')::int end, 1), 500)))
      on conflict (aparelho_id, dia, tipo, nome) do update
        set segundos = least(x.segundos + excluded.segundos, 86400), vezes = x.vezes + excluded.vezes, grupo = excluded.grupo;
      n := n + 1;
    end loop;
  end if;

  -- limpeza de vez em quando: histórico de mais de 1 ano
  if random() < 0.02 then delete from public.nv_assistido where dia < v_hoje - 366; end if;
  return jsonb_build_object('ok', true, 'gravados', n, 'codigo', v_ap.codigo,
    'licenca', jsonb_build_object('isento', v_ap.isento, 'em_teste', v_ap.em_teste,
      'valida_ate', v_ap.valida_ate, 'vencida', (not v_ap.isento and (v_ap.valida_ate is null or v_hoje > v_ap.valida_ate)),
      'dias', case when v_ap.valida_ate is not null then v_ap.valida_ate - v_hoje end));
end $$;
revoke execute on function public.nv_sinal(jsonb) from public;
grant execute on function public.nv_sinal(jsonb) to anon, authenticated;

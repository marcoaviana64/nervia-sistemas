-- TurboLiga: a trajetória passa a contar (pedido do Marco em 03/12/2026, feito em 08/12/2026).
-- Por dentro da curva o caminho é mais curto, então numa amostra de 0,1 s o carro avança um pouco mais
-- na distância da pista. A conferência do trajeto aceitava até 7,6 m por amostra; passa a 9 m.
-- cor_enviar recriada IGUAL à de 20261203000200_corrida_card.sql, só com esse número.
create or replace function public.cor_enviar(p_token text, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  j public.cor_jogadores := public._cor_jogador(p_token);
  v_comp numeric := public._cor_pista(p ->> 'pista');
  v_disp text := p ->> 'disp';
  v_voltas numeric[]; v_val boolean[]; v_set numeric[];
  v_melhor numeric; v_total numeric; i int; n int; x jsonb; d numeric; d0 numeric; lado numeric;
  v_pil jsonb := public._cor_carta(j.piloto, j.nivel);
  v_gh public.cor_fantasmas; v_novo_gh boolean := false;
  v_ganho int; v_xp int; v_nv int; v_subiu boolean;
begin
  if p is null or jsonb_typeof(p) <> 'object' or length(p::text) > 40000 then raise exception 'Corrida inválida.'; end if;
  if v_comp is null then raise exception 'Pista desconhecida.'; end if;
  if v_disp is null or v_disp not in ('pc', 'cel') then raise exception 'Aparelho inválido.'; end if;
  if j.ultimo_envio > now() - interval '45 seconds' then raise exception 'Espere um pouco antes de enviar outra corrida.'; end if;
  if jsonb_typeof(p -> 'voltas') <> 'array' or jsonb_array_length(p -> 'voltas') <> 3
     or jsonb_typeof(p -> 'validas') <> 'array' or jsonb_array_length(p -> 'validas') <> 3 then raise exception 'Corrida inválida.'; end if;
  begin
    select array_agg(e::numeric order by o) into v_voltas from jsonb_array_elements_text(p -> 'voltas') with ordinality t(e, o);
    select array_agg(e::boolean order by o) into v_val from jsonb_array_elements_text(p -> 'validas') with ordinality t(e, o);
  exception when others then raise exception 'Corrida inválida.';
  end;
  for i in 1..3 loop
    if v_voltas[i] is null or v_voltas[i] < 30 or v_voltas[i] > 600 then raise exception 'Corrida recusada: tempo de volta impossível.'; end if;
    if v_val[i] and (v_melhor is null or v_voltas[i] < v_melhor) then v_melhor := v_voltas[i]; end if;
  end loop;
  if v_val[1] and v_val[2] and v_val[3] then v_total := v_voltas[1] + v_voltas[2] + v_voltas[3]; end if;

  if v_melhor is not null then
    if jsonb_typeof(p -> 'setores') <> 'array' or jsonb_array_length(p -> 'setores') <> 3 then raise exception 'Corrida inválida.'; end if;
    begin
      select array_agg(e::numeric order by o) into v_set from jsonb_array_elements_text(p -> 'setores') with ordinality t(e, o);
    exception when others then raise exception 'Corrida inválida.';
    end;
    if v_set[1] <= 0 or v_set[2] <= 0 or v_set[3] <= 0 or abs(v_set[1] + v_set[2] + v_set[3] - v_melhor) > 0.05 then
      raise exception 'Corrida recusada: os setores não batem com a volta.';
    end if;
    if jsonb_typeof(p -> 'fantasma') <> 'array' then raise exception 'Corrida recusada: falta o trajeto da volta.'; end if;
    n := jsonb_array_length(p -> 'fantasma');
    if abs(n - (v_melhor * 10 + 1.5)) > 2.5 then raise exception 'Corrida recusada: o trajeto não confere com o tempo.'; end if;
    i := 0; d0 := null;
    for x in select e from jsonb_array_elements(p -> 'fantasma') e loop
      begin
        if jsonb_typeof(x) <> 'array' or jsonb_array_length(x) <> 2 then raise exception 'x'; end if;
        d := (x ->> 0)::numeric; lado := (x ->> 1)::numeric;
      exception when others then raise exception 'Corrida recusada: trajeto inválido.';
      end;
      if abs(lado) > 13 then raise exception 'Corrida recusada: o trajeto sai da área da pista.'; end if;
      if d0 is null then
        if d < -1 or d > 10 then raise exception 'Corrida recusada: o trajeto não começa na linha.'; end if;
      elsif d - d0 < -0.5 or d - d0 > 9 then
        raise exception 'Corrida recusada: o trajeto pula um trecho da pista.';
      end if;
      d0 := d; i := i + 1;
    end loop;
    if d0 < v_comp - 1 then raise exception 'Corrida recusada: o trajeto não completa a volta.'; end if;
  end if;

  insert into public.cor_corridas (jogador_id, pista, disp, volta, setores, total, voltas, validas, piloto, ip)
  values (j.id, p ->> 'pista', v_disp, v_melhor, v_set, v_total, v_voltas, v_val, v_pil, public._cor_ip());

  if v_melhor is not null then
    select * into v_gh from public.cor_fantasmas where jogador_id = j.id and pista = p ->> 'pista' and disp = v_disp;
    if not found or v_melhor < v_gh.volta then
      insert into public.cor_fantasmas (jogador_id, pista, disp, volta, pontos, piloto)
      values (j.id, p ->> 'pista', v_disp, v_melhor, p -> 'fantasma', v_pil)
      on conflict (jogador_id, pista, disp) do update
        set volta = excluded.volta, pontos = excluded.pontos, piloto = excluded.piloto, atualizado_em = now();
      v_novo_gh := true;
    end if;
  end if;

  -- experiência: 20 por corrida, 60 com volta válida, +40 no recorde pessoal; 300 = um nível (até o 10)
  v_ganho := case when v_melhor is null then 20 else 60 end + case when v_novo_gh then 40 else 0 end;
  v_xp := j.xp + v_ganho; v_nv := j.nivel;
  while v_xp >= 300 and v_nv < 10 loop v_xp := v_xp - 300; v_nv := v_nv + 1; end loop;
  if v_nv >= 10 then v_xp := least(v_xp, 299); end if;
  v_subiu := v_nv > j.nivel;
  update public.cor_jogadores set ultimo_envio = now(), xp = v_xp, nivel = v_nv, corridas = corridas + 1 where id = j.id
  returning * into j;

  return jsonb_build_object('ok', true, 'volta', v_melhor, 'total', v_total, 'recorde_pessoal', v_novo_gh,
                            'xp_ganho', v_ganho, 'subiu', v_subiu,
                            'eu', public._cor_eu(j),
                            'posicoes', public._cor_posicoes(j.id, p ->> 'pista', 'volta'));
end $$;

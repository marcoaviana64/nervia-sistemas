-- Mídia Indoor 2.10 (app da TV 1.14): "modo de vídeo compatível" por TV (11/12/2026: a Linum 444, TV em pé com painel
-- 1280×720, começa o vídeo e depois a tela vira listras roxas; fora do app a TV fica normal). O app normal desenha o vídeo
-- numa TextureView que gira junto com a tela; no modo compatível o vídeo vai numa SurfaceView (caminho padrão do Android)
-- e quem gira é o próprio player. Coluna nova com padrão false = comportamento de antes.

alter table public.mi_telas add column if not exists video_compativel boolean not null default false;
grant select (video_compativel) on public.mi_telas to authenticated;

create or replace function public.mi_tela_video_compativel(p_tela uuid, p_ligado boolean) returns void
language plpgsql security definer set search_path = public as $$
declare t record;
begin
  select * into t from public.mi_telas where id = p_tela;
  if not found or not public.mi_pode_ver(t.conta_id) then raise exception 'TV não encontrada.'; end if;
  if p_ligado is null then raise exception 'Informe se o modo compatível fica ligado.'; end if;
  if p_ligado = t.video_compativel then return; end if;
  update public.mi_telas set video_compativel = p_ligado where id = p_tela;
  perform public.auditar('midia_video_compativel_alterado', null, jsonb_build_object('conta', (select nome from public.mi_contas where id = t.conta_id),
    'conta_id', t.conta_id, 'tela', t.nome, 'tela_id', p_tela, 'antes', t.video_compativel, 'depois', p_ligado));
end $$;
revoke execute on function public.mi_tela_video_compativel(uuid, boolean) from public, anon;
grant execute on function public.mi_tela_video_compativel(uuid, boolean) to authenticated;

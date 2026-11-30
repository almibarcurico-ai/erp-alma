-- Comentarios solo de huéspedes que ya se fueron: el formulario de la página pide el código de una
-- reserva confirmada o terminada cuya salida ya pasó, y cada estadía deja un solo comentario.
create unique index if not exists resenas_una_por_reserva on public.resenas (reserva_id) where reserva_id is not null;

-- Valida el código antes de mostrar el formulario (no revela datos: solo la cabaña y el nombre de pila)
create or replace function public.web_resena_codigo(p_slug text, p_codigo text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare e uuid; r reservas; hoy date := (now() at time zone 'America/Santiago')::date;
begin
  select em.id into e from empresas em join suscripciones s on s.empresa_id = em.id
   where em.slug = lower(trim(p_slug)) and em.rubro = 'cabanas' and coalesce((em.web ->> 'activa')::boolean, false)
     and s.estado in ('prueba', 'activa', 'morosa');
  if e is null then raise exception 'Página no disponible'; end if;
  select * into r from reservas where empresa_id = e and codigo = upper(trim(coalesce(p_codigo, ''))) and tipo = 'reserva';
  if r.id is null or r.estado not in ('confirmada', 'completada') then raise exception 'No encontramos una estadía con ese código'; end if;
  if r.salida > hoy then raise exception 'Podrás dejar tu comentario después de tu salida (%)', to_char(r.salida, 'DD-MM-YYYY'); end if;
  if exists (select 1 from resenas where reserva_id = r.id) then raise exception 'Ya dejaste un comentario para esta estadía. ¡Gracias!'; end if;
  return jsonb_build_object('nombre', split_part(trim(coalesce(r.nombre, '')), ' ', 1),
    'cabana', (select nombre from unidades where id = r.unidad_id));
end $$;
revoke execute on function public.web_resena_codigo(text, text) from public;
grant execute on function public.web_resena_codigo(text, text) to anon, authenticated;

-- Comentario: exige el código de una estadía terminada; queda por aprobar del administrador
create or replace function public.web_resena(p_slug text, p_unidad uuid, p_nombre text, p_nota int, p_comentario text, p_codigo text)
returns void language plpgsql security definer set search_path = public as $$
declare e uuid; r reservas; nombre text := left(trim(coalesce(p_nombre, '')), 80);
        texto text := left(trim(coalesce(p_comentario, '')), 1500); hoy date := (now() at time zone 'America/Santiago')::date;
begin
  select em.id into e from empresas em join suscripciones s on s.empresa_id = em.id
   where em.slug = lower(trim(p_slug)) and em.rubro = 'cabanas' and coalesce((em.web ->> 'activa')::boolean, false)
     and s.estado in ('prueba', 'activa', 'morosa');
  if e is null then raise exception 'Página no disponible'; end if;
  select * into r from reservas where empresa_id = e and codigo = upper(trim(coalesce(p_codigo, ''))) and tipo = 'reserva';
  if r.id is null or r.estado not in ('confirmada', 'completada') then raise exception 'Para comentar necesitas el código de tu reserva'; end if;
  if r.salida > hoy then raise exception 'Podrás dejar tu comentario después de tu salida (%)', to_char(r.salida, 'DD-MM-YYYY'); end if;
  if exists (select 1 from resenas where reserva_id = r.id) then raise exception 'Ya dejaste un comentario para esta estadía. ¡Gracias!'; end if;
  if length(nombre) < 2 then nombre := coalesce(nullif(split_part(trim(coalesce(r.nombre, '')), ' ', 1), ''), 'Huésped'); end if;
  if coalesce(p_nota, 0) not between 1 and 5 then raise exception 'Elige de 1 a 5 estrellas'; end if;
  if length(texto) < 5 then raise exception 'Escribe un comentario'; end if;
  insert into resenas (empresa_id, unidad_id, reserva_id, nombre, nota, comentario, verificada)
  values (e, r.unidad_id, r.id, nombre, p_nota, texto, true);
  insert into bitacora (empresa_id, usuario, accion)
  values (e, 'Sitio web', format('Nuevo comentario de %s (%s★, reserva %s), por aprobar', nombre, p_nota, r.codigo));
end $$;

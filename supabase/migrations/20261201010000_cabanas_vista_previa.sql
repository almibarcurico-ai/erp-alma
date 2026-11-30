-- Vista previa del enlace por negocio: imagen para compartir (1200x630) e íconos (empresas.web.og, icono, icono180)
create or replace function public.web_cabanas(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'empresa', jsonb_build_object(
      'nombre', e.nombre,
      'titulo', coalesce(nullif(e.web ->> 'titulo', ''), e.nombre),
      'descripcion', e.web ->> 'descripcion',
      'color', e.web ->> 'color',
      'logo', nullif(e.web ->> 'logo', ''),
      'portada', nullif(e.web ->> 'portada', ''),
      'og', nullif(e.web ->> 'og', ''),
      'icono', nullif(e.web ->> 'icono', ''),
      'icono180', nullif(e.web ->> 'icono180', ''),
      'whatsapp', coalesce(nullif(e.web ->> 'whatsapp', ''), e.telefono),
      'email', coalesce(nullif(e.web ->> 'email', ''), e.email),
      'instagram', nullif(e.web ->> 'instagram', ''),
      'checkIn', coalesce(nullif(e.web ->> 'checkIn', ''), '15:00'),
      'checkOut', coalesce(nullif(e.web ->> 'checkOut', ''), '12:00'),
      'abonoPct', coalesce((e.web ->> 'abonoPct')::int, 30),
      'temporadas', coalesce(e.web -> 'temporadas', '[]'::jsonb),
      'reglas', e.web ->> 'reglas',
      'cancelacion', nullif(e.web ->> 'cancelacion', ''),
      'galeria', coalesce(e.web -> 'galeria', '[]'::jsonb),
      'fidelidad', case when coalesce((e.web -> 'fidelidad' ->> 'activa')::boolean, false)
        then jsonb_build_object('pct2', coalesce((e.web -> 'fidelidad' ->> 'pct2')::int, 10), 'pct3', coalesce((e.web -> 'fidelidad' ->> 'pct3')::int, 20)) end,
      'hoy', (now() at time zone 'America/Santiago')::date),
    'cabanas', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', u.id, 'nombre', u.nombre, 'propiedad', p.nombre, 'comuna', p.comuna, 'ciudad', p.ciudad,
        'lat', p.lat, 'lng', p.lng,
        'm2', u.m2, 'dormitorios', u.dormitorios, 'banos', u.banos, 'estacionamientos', u.estacionamientos,
        'descripcion', u.descripcion, 'fotos', u.fotos, 'alojamiento', u.alojamiento) order by p.nombre, u.orden)
      from unidades u join propiedades p on p.id = u.propiedad_id
      where u.empresa_id = e.id and u.publicar), '[]'::jsonb),
    'ocupado', coalesce((
      select jsonb_agg(jsonb_build_object('u', r.unidad_id, 'desde', r.llegada, 'hasta', r.salida))
      from reservas r
      where r.empresa_id = e.id and r.estado <> 'cancelada'
        and r.salida >= (now() at time zone 'America/Santiago')::date
        and r.llegada < (now() at time zone 'America/Santiago')::date + 550), '[]'::jsonb),
    'resenas', coalesce((
      select jsonb_agg(x order by x ->> 'creado' desc) from (
        select jsonb_build_object('nombre', split_part(trim(r.nombre), ' ', 1), 'nota', r.nota, 'comentario', r.comentario,
                 'respuesta', r.respuesta, 'verificada', r.verificada, 'creado', r.creado, 'unidad', r.unidad_id) x
        from resenas r where r.empresa_id = e.id and r.publicada order by r.creado desc limit 60) s), '[]'::jsonb))
  from empresas e join suscripciones s on s.empresa_id = e.id
  where e.slug = lower(trim(p_slug)) and e.rubro = 'cabanas'
    and coalesce((e.web ->> 'activa')::boolean, false)
    and s.estado in ('prueba', 'activa', 'morosa')
$$;
revoke execute on function public.web_cabanas(text) from public;
grant execute on function public.web_cabanas(text) to anon, authenticated;

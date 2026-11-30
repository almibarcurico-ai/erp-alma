-- Arriendo de cabañas por noche: reservas con calendario, tarifas por temporada y reseñas.
-- Una empresa con rubro 'cabanas' publica sus cabañas en /reservas/<slug>: el público ve fotos,
-- disponibilidad y reseñas, reserva (queda pendiente hasta que el administrador la confirma)
-- y deja comentarios (se publican cuando el administrador los aprueba).
-- El público no lee tablas: solo llama a web_cabanas, web_reservar y web_resena.

-- ─── Esquema ────────────────────────────────────────────────────────────────
alter table public.empresas
  add column if not exists rubro text not null default 'inmobiliaria' check (rubro in ('inmobiliaria', 'cabanas'));
-- empresas.web, para cabañas, suma: checkIn, checkOut, abonoPct, temporadas [{nombre, desde, hasta}],
-- pago (datos de transferencia, se muestran al reservar), reglas, instagram

-- precioNoche, precioAlta (temporada alta), capacidad, minNoches, comodidades [texto]
alter table public.unidades
  add column if not exists alojamiento jsonb not null default '{}';

create table public.reservas (
  id          uuid primary key default gen_random_uuid(),
  empresa_id  uuid not null references public.empresas on delete cascade,
  unidad_id   uuid not null references public.unidades on delete cascade,
  codigo      text not null default upper(substr(md5(gen_random_uuid()::text), 1, 6)),
  tipo        text not null default 'reserva' check (tipo in ('reserva', 'bloqueo')),
  estado      text not null default 'pendiente' check (estado in ('pendiente', 'confirmada', 'cancelada', 'completada')),
  origen      text not null default 'admin' check (origen in ('web', 'admin')),
  llegada     date not null,
  salida      date not null,
  personas    int check (personas between 1 and 50),
  nombre      text,
  telefono    text,
  email       text,
  mensaje     text,                     -- lo que escribió el huésped
  nota        text,                     -- nota interna
  total       int not null default 0 check (total >= 0),
  abono       int not null default 0 check (abono >= 0),
  pagado      int not null default 0 check (pagado >= 0),
  creado      timestamptz not null default now(),
  actualizado timestamptz not null default now(),
  check (salida > llegada),
  check (salida - llegada <= 90)
);
create unique index reservas_codigo on public.reservas (empresa_id, codigo);
create index reservas_unidad_fechas on public.reservas (unidad_id, llegada, salida) where estado <> 'cancelada';
create index reservas_empresa on public.reservas (empresa_id, llegada);

create table public.resenas (
  id          uuid primary key default gen_random_uuid(),
  empresa_id  uuid not null references public.empresas on delete cascade,
  unidad_id   uuid references public.unidades on delete set null,
  reserva_id  uuid references public.reservas on delete set null,
  nombre      text not null,
  nota        int not null check (nota between 1 and 5),
  comentario  text not null,
  respuesta   text,
  publicada   boolean not null default false,
  verificada  boolean not null default false,   -- dejó el código de una reserva real
  creado      timestamptz not null default now()
);
create index resenas_empresa on public.resenas (empresa_id, creado desc);

-- ─── Reglas ─────────────────────────────────────────────────────────────────
-- Sin fechas cruzadas en una misma cabaña (las canceladas no cuentan). Se bloquea por cabaña
-- para que dos reservas simultáneas no pasen ambas la verificación.
create or replace function privado.validar_reserva() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from unidades u where u.id = new.unidad_id and u.empresa_id = new.empresa_id) then
    raise exception 'La cabaña no pertenece a la empresa';
  end if;
  new.actualizado := now();
  if new.estado = 'cancelada' then return new; end if;
  perform pg_advisory_xact_lock(hashtext(new.unidad_id::text));
  if exists (select 1 from reservas r where r.unidad_id = new.unidad_id and r.id <> new.id and r.estado <> 'cancelada'
               and r.llegada < new.salida and new.llegada < r.salida) then
    raise exception 'Esas fechas ya están ocupadas en esta cabaña';
  end if;
  return new;
end $$;
revoke execute on function privado.validar_reserva() from public, anon, authenticated;
create trigger reservas_validar before insert or update on public.reservas
  for each row execute function privado.validar_reserva();

-- Precio de una estadía: cada noche vale la tarifa de temporada alta si cae en una temporada
-- (y la cabaña tiene tarifa alta), si no la tarifa normal. La app usa el mismo cálculo.
create or replace function privado.precio_estadia(a jsonb, temporadas jsonb, llegada date, salida date) returns int
language sql immutable set search_path = '' as $$
  select coalesce(sum(case
    when coalesce((a ->> 'precioAlta')::int, 0) > 0 and exists (
      select 1 from jsonb_array_elements(coalesce(temporadas, '[]'::jsonb)) t
      where d::date between (t ->> 'desde')::date and (t ->> 'hasta')::date)
    then (a ->> 'precioAlta')::int
    else coalesce((a ->> 'precioNoche')::int, 0) end), 0)::int
  from generate_series(llegada, salida - 1, interval '1 day') d
$$;
revoke execute on function privado.precio_estadia(jsonb, jsonb, date, date) from public, anon, authenticated;

-- ─── Permisos (RLS) ─────────────────────────────────────────────────────────
alter table public.reservas enable row level security;
alter table public.resenas enable row level security;
do $$
declare t text;
begin
  foreach t in array array['reservas', 'resenas'] loop
    execute format('create policy %1$s_lectura on public.%1$I for select to authenticated using (privado.es_miembro(empresa_id))', t);
    execute format('create policy %1$s_insertar on public.%1$I for insert to authenticated with check (privado.es_miembro(empresa_id) and privado.empresa_operativa(empresa_id))', t);
    execute format('create policy %1$s_editar on public.%1$I for update to authenticated using (privado.es_miembro(empresa_id)) with check (privado.es_miembro(empresa_id) and privado.empresa_operativa(empresa_id))', t);
    execute format('create policy %1$s_borrar on public.%1$I for delete to authenticated using (privado.es_admin(empresa_id) and privado.empresa_operativa(empresa_id))', t);
  end loop;
end $$;

alter publication supabase_realtime add table public.reservas, public.resenas;

-- ─── Página pública ─────────────────────────────────────────────────────────
-- Cabañas publicadas, fechas ocupadas (sin datos de huéspedes) y reseñas aprobadas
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
      'whatsapp', coalesce(nullif(e.web ->> 'whatsapp', ''), e.telefono),
      'email', coalesce(nullif(e.web ->> 'email', ''), e.email),
      'instagram', nullif(e.web ->> 'instagram', ''),
      'checkIn', coalesce(nullif(e.web ->> 'checkIn', ''), '15:00'),
      'checkOut', coalesce(nullif(e.web ->> 'checkOut', ''), '12:00'),
      'abonoPct', coalesce((e.web ->> 'abonoPct')::int, 30),
      'temporadas', coalesce(e.web -> 'temporadas', '[]'::jsonb),
      'reglas', e.web ->> 'reglas',
      'hoy', (now() at time zone 'America/Santiago')::date),
    'cabanas', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', u.id, 'nombre', u.nombre, 'propiedad', p.nombre, 'comuna', p.comuna, 'ciudad', p.ciudad,
        'lat', round(p.lat::numeric, 3), 'lng', round(p.lng::numeric, 3),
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

-- Reserva desde la página: el precio lo calcula el servidor; queda pendiente y bloquea las fechas
create or replace function public.web_reservar(p_slug text, p_unidad uuid, p_llegada date, p_salida date, p_personas int,
  p_nombre text, p_telefono text, p_email text, p_mensaje text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e empresas; u unidades; hoy date := (now() at time zone 'America/Santiago')::date;
        nombre text := left(trim(coalesce(p_nombre, '')), 100);
        tel text := left(trim(coalesce(p_telefono, '')), 30);
        correo text := left(lower(trim(coalesce(p_email, ''))), 120);
        noches int := p_salida - p_llegada; total int; abono int; r reservas;
begin
  select em.* into e from empresas em join suscripciones s on s.empresa_id = em.id
   where em.slug = lower(trim(p_slug)) and em.rubro = 'cabanas' and coalesce((em.web ->> 'activa')::boolean, false)
     and s.estado in ('prueba', 'activa', 'morosa');
  if e.id is null then raise exception 'Página no disponible'; end if;
  select * into u from unidades where id = p_unidad and empresa_id = e.id and publicar;
  if u.id is null then raise exception 'Cabaña no disponible'; end if;
  if p_llegada is null or p_salida is null or noches < 1 then raise exception 'Elige las fechas de llegada y salida'; end if;
  if p_llegada < hoy then raise exception 'La fecha de llegada ya pasó'; end if;
  if p_llegada > hoy + 540 then raise exception 'Aún no recibimos reservas para esas fechas'; end if;
  if noches > 30 then raise exception 'Para estadías de más de 30 noches escríbenos por WhatsApp'; end if;
  if noches < greatest(coalesce((u.alojamiento ->> 'minNoches')::int, 1), 1) then
    raise exception 'Esta cabaña se arrienda por un mínimo de % noches', (u.alojamiento ->> 'minNoches')::int;
  end if;
  if coalesce(p_personas, 0) < 1 then raise exception 'Indica cuántas personas son'; end if;
  if coalesce((u.alojamiento ->> 'capacidad')::int, 0) > 0 and p_personas > (u.alojamiento ->> 'capacidad')::int then
    raise exception 'Esta cabaña es para máximo % personas', (u.alojamiento ->> 'capacidad')::int;
  end if;
  if length(nombre) < 2 then raise exception 'Ingresa tu nombre'; end if;
  if length(regexp_replace(tel, '\D', '', 'g')) < 8 then raise exception 'Ingresa un teléfono válido para confirmar tu reserva'; end if;
  if correo <> '' and correo !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Correo inválido'; end if;
  -- límites contra abuso
  if (select count(*) from reservas where empresa_id = e.id and origen = 'web' and creado > now() - interval '1 hour') >= 20 then
    raise exception 'Demasiadas solicitudes. Intenta más tarde o escríbenos por WhatsApp.';
  end if;
  if (select count(*) from reservas where empresa_id = e.id and origen = 'web' and estado = 'pendiente'
        and regexp_replace(telefono, '\D', '', 'g') = regexp_replace(tel, '\D', '', 'g')) >= 3 then
    raise exception 'Ya tienes reservas pendientes de confirmar. Escríbenos por WhatsApp.';
  end if;
  total := privado.precio_estadia(u.alojamiento, e.web -> 'temporadas', p_llegada, p_salida);
  abono := round(total * coalesce((e.web ->> 'abonoPct')::int, 30) / 100.0);
  begin
    insert into reservas (empresa_id, unidad_id, origen, llegada, salida, personas, nombre, telefono, email, mensaje, total, abono)
    values (e.id, u.id, 'web', p_llegada, p_salida, p_personas, nombre, tel, nullif(correo, ''),
            nullif(left(trim(coalesce(p_mensaje, '')), 1000), ''), total, abono)
    returning * into r;
  exception when unique_violation then
    -- código repetido (muy improbable): se reintenta una vez con otro
    insert into reservas (empresa_id, unidad_id, origen, llegada, salida, personas, nombre, telefono, email, mensaje, total, abono, codigo)
    values (e.id, u.id, 'web', p_llegada, p_salida, p_personas, nombre, tel, nullif(correo, ''),
            nullif(left(trim(coalesce(p_mensaje, '')), 1000), ''), total, abono, upper(substr(md5(random()::text), 1, 6)))
    returning * into r;
  end;
  insert into bitacora (empresa_id, usuario, accion)
  values (e.id, 'Sitio web', format('Nueva reserva %s desde la web: %s, %s, %s al %s (%s noches)', r.codigo, nombre, u.nombre,
          to_char(p_llegada, 'DD-MM-YYYY'), to_char(p_salida, 'DD-MM-YYYY'), noches));
  return jsonb_build_object('codigo', r.codigo, 'noches', noches, 'total', total, 'abono', abono, 'pago', nullif(e.web ->> 'pago', ''));
end $$;
revoke execute on function public.web_reservar(text, uuid, date, date, int, text, text, text, text) from public;
grant execute on function public.web_reservar(text, uuid, date, date, int, text, text, text, text) to anon, authenticated;

-- Comentario desde la página: queda oculto hasta que el administrador lo aprueba
create or replace function public.web_resena(p_slug text, p_unidad uuid, p_nombre text, p_nota int, p_comentario text, p_codigo text)
returns void language plpgsql security definer set search_path = public as $$
declare e uuid; nombre text := left(trim(coalesce(p_nombre, '')), 80);
        texto text := left(trim(coalesce(p_comentario, '')), 1500); res uuid; uni uuid := p_unidad; uni_res uuid;
begin
  select em.id into e from empresas em join suscripciones s on s.empresa_id = em.id
   where em.slug = lower(trim(p_slug)) and em.rubro = 'cabanas' and coalesce((em.web ->> 'activa')::boolean, false)
     and s.estado in ('prueba', 'activa', 'morosa');
  if e is null then raise exception 'Página no disponible'; end if;
  if uni is not null and not exists (select 1 from unidades where id = uni and empresa_id = e) then uni := null; end if;
  if length(nombre) < 2 then raise exception 'Ingresa tu nombre'; end if;
  if coalesce(p_nota, 0) not between 1 and 5 then raise exception 'Elige de 1 a 5 estrellas'; end if;
  if length(texto) < 5 then raise exception 'Escribe un comentario'; end if;
  if (select count(*) from resenas where empresa_id = e and creado > now() - interval '1 hour') >= 15 then
    raise exception 'Demasiados comentarios. Intenta más tarde.';
  end if;
  if coalesce(trim(p_codigo), '') <> '' then
    select id, unidad_id into res, uni_res from reservas
     where empresa_id = e and codigo = upper(trim(p_codigo)) and tipo = 'reserva' and estado in ('confirmada', 'completada');
    uni := coalesce(uni, uni_res);
  end if;
  insert into resenas (empresa_id, unidad_id, reserva_id, nombre, nota, comentario, verificada)
  values (e, uni, res, nombre, p_nota, texto, res is not null);
  insert into bitacora (empresa_id, usuario, accion) values (e, 'Sitio web', format('Nuevo comentario de %s (%s★), por aprobar', nombre, p_nota));
end $$;
revoke execute on function public.web_resena(text, uuid, text, int, text, text) from public;
grant execute on function public.web_resena(text, uuid, text, int, text, text) to anon, authenticated;

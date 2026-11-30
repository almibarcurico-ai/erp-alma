-- Tarjeta de socio (fidelización) de las cabañas. El cliente la crea en la página con nombre,
-- WhatsApp, RUT y cumpleaños; el WhatsApp lo identifica. Descuento según estadías anteriores:
-- 2ª estadía empresas.web.fidelidad.pct2 (10%), 3ª y siguientes pct3 (20%). Una estadía cuenta
-- cuando la reserva está terminada, o confirmada y su salida ya pasó.

create table public.socios (
  id          uuid primary key default gen_random_uuid(),
  empresa_id  uuid not null references public.empresas on delete cascade,
  codigo      text not null default upper(substr(md5(gen_random_uuid()::text), 1, 6)),
  nombre      text not null,
  telefono    text not null,             -- normalizado: solo dígitos, con 56
  rut         text,
  cumpleanos  date,
  visitas_previas int not null default 0 check (visitas_previas >= 0),  -- estadías antes del sistema
  notas       text,
  origen      text not null default 'web' check (origen in ('web', 'admin')),
  creado      timestamptz not null default now()
);
create unique index socios_telefono on public.socios (empresa_id, telefono);
create unique index socios_codigo on public.socios (empresa_id, codigo);

alter table public.reservas
  add column socio_id uuid references public.socios on delete set null,
  add column descuento_pct int not null default 0 check (descuento_pct between 0 and 100);

alter table public.socios enable row level security;
create policy socios_lectura on public.socios for select to authenticated using (privado.es_miembro(empresa_id));
create policy socios_insertar on public.socios for insert to authenticated with check (privado.es_miembro(empresa_id) and privado.empresa_operativa(empresa_id));
create policy socios_editar on public.socios for update to authenticated using (privado.es_miembro(empresa_id)) with check (privado.es_miembro(empresa_id) and privado.empresa_operativa(empresa_id));
create policy socios_borrar on public.socios for delete to authenticated using (privado.es_admin(empresa_id) and privado.empresa_operativa(empresa_id));
alter publication supabase_realtime add table public.socios;

-- Teléfono chileno normalizado (igual que la app): 9 dígitos que parten en 9 → 56…; 8 dígitos → 569…
create or replace function privado.tel_norm(t text) returns text
language sql immutable set search_path = '' as $$
  select case when length(d) = 9 and left(d, 1) = '9' then '56' || d when length(d) = 8 then '569' || d else d end
  from (select regexp_replace(coalesce(t, ''), '\D', '', 'g') as d) x
$$;

create or replace function privado.normalizar_socio() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.telefono := privado.tel_norm(new.telefono);
  if length(new.telefono) < 8 then raise exception 'Teléfono inválido'; end if;
  return new;
end $$;
create trigger socios_normalizar before insert or update on public.socios for each row execute function privado.normalizar_socio();

-- Estadías del socio: las previas más las reservas (suyas o con su WhatsApp) ya hechas
create or replace function privado.visitas_socio(p_socio uuid) returns int
language sql stable security definer set search_path = public as $$
  select s.visitas_previas + (select count(*)::int from reservas r
    where r.empresa_id = s.empresa_id and r.tipo = 'reserva'
      and (r.socio_id = s.id or privado.tel_norm(r.telefono) = s.telefono)
      and (r.estado = 'completada' or (r.estado = 'confirmada' and r.salida <= (now() at time zone 'America/Santiago')::date)))
  from socios s where s.id = p_socio
$$;

create or replace function privado.descuento_socio(web jsonb, visitas int) returns int
language sql immutable set search_path = '' as $$
  select case when not coalesce((web -> 'fidelidad' ->> 'activa')::boolean, false) then 0
    when visitas >= 2 then coalesce((web -> 'fidelidad' ->> 'pct3')::int, 20)
    when visitas = 1 then coalesce((web -> 'fidelidad' ->> 'pct2')::int, 10)
    else 0 end
$$;
revoke execute on function privado.tel_norm(text), privado.normalizar_socio(), privado.visitas_socio(uuid), privado.descuento_socio(jsonb, int) from public, anon;
grant execute on function privado.tel_norm(text), privado.visitas_socio(uuid), privado.descuento_socio(jsonb, int) to authenticated;

create or replace function privado.empresa_cabanas(p_slug text) returns empresas
language sql stable security definer set search_path = public as $$
  select em.* from empresas em join suscripciones s on s.empresa_id = em.id
   where em.slug = lower(trim(p_slug)) and em.rubro = 'cabanas' and coalesce((em.web ->> 'activa')::boolean, false)
     and s.estado in ('prueba', 'activa', 'morosa')
$$;
revoke execute on function privado.empresa_cabanas(text) from public, anon, authenticated;

-- Tarjeta pública (solo nombre de pila, estadías y descuento)
create or replace function privado.tarjeta_json(s socios, web jsonb) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('codigo', s.codigo, 'nombre', split_part(trim(s.nombre), ' ', 1),
    'visitas', privado.visitas_socio(s.id), 'descuento', privado.descuento_socio(web, privado.visitas_socio(s.id)),
    'desde', to_char(s.creado at time zone 'America/Santiago', 'YYYY-MM-DD'))
$$;
revoke execute on function privado.tarjeta_json(socios, jsonb) from public, anon, authenticated;

create or replace function public.web_socio_registro(p_slug text, p_nombre text, p_telefono text, p_rut text, p_cumpleanos date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e empresas := privado.empresa_cabanas(p_slug); s socios; nombre text := left(trim(coalesce(p_nombre, '')), 100);
        tel text := privado.tel_norm(p_telefono); rut text := nullif(left(upper(regexp_replace(coalesce(p_rut, ''), '[^0-9kK-]', '', 'g')), 12), '');
begin
  if e.id is null or not coalesce((e.web -> 'fidelidad' ->> 'activa')::boolean, false) then raise exception 'La tarjeta de socio no está disponible'; end if;
  if length(nombre) < 3 then raise exception 'Ingresa tu nombre y apellido'; end if;
  if length(tel) < 11 then raise exception 'Ingresa tu WhatsApp (ej: +56 9 1234 5678)'; end if;
  if p_cumpleanos is not null and (p_cumpleanos > current_date or p_cumpleanos < current_date - interval '110 years') then raise exception 'Revisa tu fecha de cumpleaños'; end if;
  if exists (select 1 from socios where empresa_id = e.id and telefono = tel) then
    raise exception 'Ese WhatsApp ya tiene tarjeta. Consúltala con tu código o escríbenos por WhatsApp.';
  end if;
  if (select count(*) from socios where empresa_id = e.id and origen = 'web' and creado > now() - interval '1 hour') >= 30 then
    raise exception 'Demasiadas solicitudes. Intenta más tarde.';
  end if;
  insert into socios (empresa_id, nombre, telefono, rut, cumpleanos) values (e.id, nombre, tel, rut, p_cumpleanos) returning * into s;
  insert into bitacora (empresa_id, usuario, accion) values (e.id, 'Sitio web', format('Nuevo socio desde la web: %s (tarjeta %s)', nombre, s.codigo));
  return privado.tarjeta_json(s, e.web);
end $$;

create or replace function public.web_socio_tarjeta(p_slug text, p_codigo text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare e empresas := privado.empresa_cabanas(p_slug); s socios;
begin
  if e.id is null then raise exception 'Página no disponible'; end if;
  select * into s from socios where empresa_id = e.id and codigo = upper(trim(coalesce(p_codigo, '')));
  if s.id is null then raise exception 'No encontramos una tarjeta con ese código'; end if;
  return privado.tarjeta_json(s, e.web);
end $$;

-- Descuento que corresponde a un WhatsApp al reservar (solo el porcentaje)
create or replace function public.web_socio_descuento(p_slug text, p_telefono text) returns int
language sql stable security definer set search_path = public as $$
  select coalesce((select privado.descuento_socio(e.web, privado.visitas_socio(s.id))
    from socios s where s.empresa_id = e.id and s.telefono = privado.tel_norm(p_telefono)), 0)
  from (select (privado.empresa_cabanas(p_slug)).*) e where e.id is not null
$$;

revoke execute on function public.web_socio_registro(text, text, text, text, date), public.web_socio_tarjeta(text, text), public.web_socio_descuento(text, text) from public;
grant execute on function public.web_socio_registro(text, text, text, text, date), public.web_socio_tarjeta(text, text), public.web_socio_descuento(text, text) to anon, authenticated;

-- Reserva desde la página: aplica el descuento del socio
create or replace function public.web_reservar(p_slug text, p_unidad uuid, p_llegada date, p_salida date, p_personas int,
  p_nombre text, p_telefono text, p_email text, p_mensaje text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e empresas; u unidades; hoy date := (now() at time zone 'America/Santiago')::date;
        nombre text := left(trim(coalesce(p_nombre, '')), 100);
        tel text := left(trim(coalesce(p_telefono, '')), 30);
        correo text := left(lower(trim(coalesce(p_email, ''))), 120);
        noches int := p_salida - p_llegada; total int; abono int; r reservas; socio socios; dcto int := 0;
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
  -- tarjeta de socio: descuento según las estadías anteriores del mismo WhatsApp
  select * into socio from socios where empresa_id = e.id and telefono = privado.tel_norm(tel);
  if socio.id is not null then dcto := privado.descuento_socio(e.web, privado.visitas_socio(socio.id)); end if;
  total := round(total * (100 - dcto) / 100.0);
  abono := round(total * coalesce((e.web ->> 'abonoPct')::int, 30) / 100.0);
  begin
    insert into reservas (empresa_id, unidad_id, origen, llegada, salida, personas, nombre, telefono, email, mensaje, total, abono, socio_id, descuento_pct)
    values (e.id, u.id, 'web', p_llegada, p_salida, p_personas, nombre, tel, nullif(correo, ''),
            nullif(left(trim(coalesce(p_mensaje, '')), 1000), ''), total, abono, socio.id, dcto)
    returning * into r;
  exception when unique_violation then
    -- código repetido (muy improbable): se reintenta una vez con otro
    insert into reservas (empresa_id, unidad_id, origen, llegada, salida, personas, nombre, telefono, email, mensaje, total, abono, socio_id, descuento_pct, codigo)
    values (e.id, u.id, 'web', p_llegada, p_salida, p_personas, nombre, tel, nullif(correo, ''),
            nullif(left(trim(coalesce(p_mensaje, '')), 1000), ''), total, abono, socio.id, dcto, upper(substr(md5(random()::text), 1, 6)))
    returning * into r;
  end;
  insert into bitacora (empresa_id, usuario, accion)
  values (e.id, 'Sitio web', format('Nueva reserva %s desde la web: %s, %s, %s al %s (%s noches)', r.codigo, nombre, u.nombre,
          to_char(p_llegada, 'DD-MM-YYYY'), to_char(p_salida, 'DD-MM-YYYY'), noches)
          || case when dcto > 0 then format(' · socio %s, %s%% de descuento', socio.codigo, dcto) else '' end);
  return jsonb_build_object('codigo', r.codigo, 'noches', noches, 'total', total, 'abono', abono, 'descuento', dcto, 'pago', nullif(e.web ->> 'pago', ''));
end $$;
revoke execute on function public.web_reservar(text, uuid, date, date, int, text, text, text, text) from public;
grant execute on function public.web_reservar(text, uuid, date, date, int, text, text, text, text) to anon, authenticated;

-- La página recibe la configuración de la tarjeta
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

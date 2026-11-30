# erp-alma
almibarcurico-ai

## Qipo Arriendos (`arriendos/`)

Plataforma de gestión de arriendos para propiedades y centros comerciales. Es una sola página (`arriendos/index.html`) publicada en Vercel en el proyecto `qipo-arriendos` (directorio raíz `arriendos`).

- **Mapa interactivo** (mapa/satélite) con todas las propiedades y locales. El color indica el estado de cobro (atrasado, vence hoy, por vencer, pendiente, pagado, desocupada). Al pasar el mouse se ven los datos generales y al hacer clic se abre la ficha.
- **Ficha completa** con los datos de la propiedad, del arrendatario y del arriendo (fechas, día de pago, renta en UF o CLP, garantía), además de fotos, pagos y documentos.
- **Multas automáticas** según el contrato (por día, fija o porcentual, con días de gracia y tope). Solo se cobran si el dueño las activa, y el dueño puede condonarlas.
- **Cobranza** con registro de pagos y avisos por WhatsApp o correo usando plantillas (recordatorio, atraso, pago recibido, término de contrato).
- **Desocupadas**: se envía la ficha a un interesado por WhatsApp o correo, se comparten las fotos desde el celular o se genera una ficha en PDF. Cada envío queda registrado.
- **Contratos y anexos**: contrato habitacional y comercial, anexos de renta, de prórroga y libre, acta de término, aviso de no renovación, carta de cobranza y acta de entrega. Se pueden editar e imprimir en PDF o descargar en Word.
- **Panel del dueño**: ingresos del mes en tiempo real, morosidad, ocupación, ingresos de los últimos 6 meses y alertas.
- **Cuentas en la nube (Supabase)**: cada empresa cliente se registra sola con 14 días de prueba y ve solo sus datos. Roles por empresa: **super administrador** (todo), **administrador** (todo salvo los super administradores) y, en las corredoras, **corredor** (opera la cartera y cobra un % de la comisión de administración de las propiedades a su cargo; no ve datos bancarios ni liquidaciones). Los cambios se ven en tiempo real en todos los equipos y todo queda en la bitácora; las acciones sensibles las registra el servidor.
- La **UF** se actualiza automáticamente desde mindicador.cl, y también se puede ingresar a mano.

### Cabañas: arriendo por noche (`arriendos/reservas/`)

Una empresa con **tipo de negocio “Cabañas / arriendo por noche”** (Configuración) cambia el menú a **Reservas** y **Comentarios**:

- **Página de reservas** en `/reservas/<slug>` (el enlace que se envía a los clientes): cabañas con fotos, comodidades, capacidad y precio por noche; calendario de disponibilidad; reserva en línea con el total calculado (tarifa normal o de temporada alta, mínimo de noches, capacidad); botón de WhatsApp para dudas; comentarios con estrellas solo después del check-out: el huésped ingresa el código de su reserva (una vez por estadía) y el comentario se publica cuando el administrador lo aprueba.
- **Reservas**: calendario por cabaña, reservas por confirmar (las de la web), próximas e historial; confirmar, registrar abono o pago, cancelar, bloquear fechas y mensajes de WhatsApp listos (datos de pago, confirmación, recordatorio de llegada, pedir comentario).
- **Galería de fotos** (Configuración → Galería de fotos): fotos con título de las cabañas y del entorno, en una sección de la página con visor.
- **Tarjeta de socio** (fidelización): el cliente la crea en la página con nombre, WhatsApp, RUT y cumpleaños; al reservar con ese WhatsApp recibe el descuento automático (2ª estadía 10%, 3ª y siguientes 20%, configurable). Vista **Socios** en el panel, con cumpleaños del mes y visitas.
- **Vista previa del enlace por negocio:** `/reservas/<slug>` pasa por la función `api/reserva.js`, que pone título, descripción, imagen para compartir (`web.og`, 1200×630), íconos (`web.icono`, `web.icono180`), datos para Google (LodgingBusiness) y los datos de la página ya incluidos. Si la base no responde, entrega la página sin cambios.
- Cada cabaña es una unidad con `alojamiento` (tarifa, tarifa alta, capacidad, mínimo de noches, comodidades). Las reglas generales (check-in/out, % de abono, temporadas, datos de pago, reglas de la casa) van en `empresas.web`.
- El público solo llama a `web_cabanas`, `web_reservar` y `web_resena`. El precio lo calcula el servidor y la base impide fechas cruzadas en una misma cabaña.

Primera empresa: **Cabañas Aires de Lobeño** → `/reservas/aires-de-lobeno`.

### Base de datos

Proyecto Supabase `qipo-arriendos`. Las migraciones están en `supabase/migrations/`:

| Migración | Estado |
|---|---|
| `20261020000000_esquema_inicial.sql` | aplicada |
| `20261020010000_funciones_privadas.sql` | aplicada |
| `20261020020000_optimizar_politicas.sql` | **pendiente**: aplicar desde el editor SQL de Supabase |
| `20261020030000_registro_e_invitaciones.sql` | aplicada |
| `20261021000000_servicios_unidades.sql` | aplicada |
| `20261021010000_iva_opcional.sql` | aplicada |
| `20261021020000_inventario_unidades.sql` | aplicada |
| `20261021030000_abonos.sql` | aplicada |
| `20261021040000_reajuste.sql` | aplicada |
| `20261022000000_fotos_storage.sql` | aplicada |
| `20261022010000_planes_propietarios_liquidaciones.sql` | aplicada |
| `20261022020000_search_path_funciones.sql` | aplicada |
| `20261022030000_pagina_web.sql` | aplicada |
| `20261022040000_web_arrendadas.sql` | aplicada |
| `20261022050000_web_logo.sql` | aplicada |
| `20261022060000_acceso_soporte.sql` | aplicada |
| `20261023000000_reajustes_ipc_uf.sql` | aplicada |
| `20261024000000_roles_corredores_seguridad.sql` | aplicada (reemplaza las políticas; `20261020020000_optimizar_politicas.sql` queda superada) |
| `20261025000000_contrato_al_dia_hasta.sql` | aplicada |
| `20261026000000_fotos_privadas_inventario.sql` | aplicada |
| `20261130000000_cabanas_reservas.sql` | aplicada |
| `20261130010000_cabanas_galeria.sql` | aplicada |
| `20261130020000_cabanas_ubicacion_exacta.sql` | aplicada |
| `20261130030000_resenas_despues_checkout.sql` | aplicada |
| `20261130040000_tarjeta_socio.sql` | aplicada (en 3 partes: `tarjeta_socio_1_esquema`, `_2_reservar`, `_3_web`) |
| `20261201000000_cabanas_cancelacion.sql` | aplicada |
| `20261201010000_cabanas_vista_previa.sql` | aplicada |

Los administradores de plataforma (Torre de Control HM) se cargan en `privado.admins_invitados` directamente en la base y quedan activos al registrarse con ese correo. La función `plataforma_empresas()` resume cada empresa cliente (plan, estado, unidades, ingreso mensual). Todo lo de plataforma exige verificación en dos pasos, y Soporte HM entra a una empresa solo con un acceso temporal de 2 horas (`abrir_acceso_soporte`) que el cliente ve en su bitácora.

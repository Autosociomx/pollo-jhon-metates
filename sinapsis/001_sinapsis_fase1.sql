-- Sinapsis · Fase 1 · Pollo Jhon Suc. Metates
-- Una sola fuente (menu_items + settings) y una sola vía de escritura:
-- solicitud -> vista previa -> NIP de la dueña -> publicación -> registro.

create schema if not exists sinapsis;
revoke all on schema sinapsis from public, anon, authenticated;

-- 1) Cierre de la escritura abierta: antes cualquiera con la clave pública podía cambiar precios.
revoke all on function public.actualizar_precio_menu(text,integer,boolean) from public, anon, authenticated;
revoke all on function public.guardar_ajuste(text,text) from public, anon, authenticated;
revoke all on function public.borrar_ajuste(text) from public, anon, authenticated;
revoke insert, update, delete, truncate on public.menu_items, public.settings from public, anon, authenticated;

-- 2) Tablas internas (no expuestas en la API)
create table sinapsis.accesos (
  id bigint generated always as identity primary key,
  nombre text not null,
  telefono text unique check (telefono ~ '^[0-9]{10}$'),
  token_hash text not null unique,
  pin_hash text,
  intentos int not null default 0,
  bloqueado_hasta timestamptz,
  activo boolean not null default true,
  creado timestamptz not null default now()
);
create table sinapsis.solicitudes (
  id bigint generated always as identity primary key,
  vista_hash text not null unique,
  acceso_id bigint not null references sinapsis.accesos(id),
  canal text not null check (canal in ('panel','whatsapp')),
  mensaje_id text unique,
  texto text,
  cambios jsonb not null,
  revierte_a bigint,
  estado text not null default 'pendiente' check (estado in ('pendiente','publicada','cancelada')),
  segundos_captura int,
  creada timestamptz not null default now(),
  vence timestamptz not null default now() + interval '24 hours',
  resuelta timestamptz
);
create index on sinapsis.solicitudes (acceso_id);
create table sinapsis.registro (
  id bigint generated always as identity primary key,
  solicitud_id bigint references sinapsis.solicitudes(id),
  quien text not null,
  canal text not null,
  tipo text not null,
  item text,
  nombre text not null,
  anterior jsonb not null,
  nuevo jsonb not null,
  revierte_a bigint references sinapsis.registro(id),
  cuando timestamptz not null default now()
);
create index on sinapsis.registro (solicitud_id);
create index on sinapsis.registro (revierte_a);
alter table sinapsis.accesos enable row level security;
alter table sinapsis.solicitudes enable row level security;
alter table sinapsis.registro enable row level security;

-- El registro no se edita ni se borra.
create function sinapsis.registro_inmutable() returns trigger language plpgsql set search_path = '' as $$
begin raise exception 'El registro de cambios no se modifica.'; end $$;
create trigger registro_inmutable before update or delete on sinapsis.registro
  for each row execute function sinapsis.registro_inmutable();

-- 3) Datos: ficha canónica vigente (21-dic-2026). No cambia ningún precio.
with v(key, value) as (values
  ('hours_text','Miércoles a lunes, 3:00 p.m. a 9:00 p.m. Martes descansamos.'),
  ('promo_inicio','2026-11-30'),
  ('promo_fin','2026-12-15')
), antes as (
  select v.key, v.value, s.value as previo from v left join public.settings s using (key)
), reg as (
  insert into sinapsis.registro (quien, canal, tipo, item, nombre, anterior, nuevo)
  select 'Sistema (alta de Sinapsis)','migracion','ajuste', key, key, coalesce(to_jsonb(previo),'null'::jsonb), to_jsonb(value)
  from antes where previo is distinct from value
)
insert into public.settings (key, value) select key, value from v
on conflict (key) do update set value = excluded.value, updated_at = now();
delete from public.settings where key = 'promo_validity';

-- 4) Lectura del estado
create function sinapsis.hoy() returns date language sql stable set search_path = '' as
$$ select (now() at time zone 'America/Mazatlan')::date $$;

create function sinapsis.promo() returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'texto', coalesce(max(value) filter (where key='promo_text'),''),
    'activa', coalesce(max(value) filter (where key='promo_active'),'false')='true',
    'inicio', nullif(max(value) filter (where key='promo_inicio'),''),
    'fin', nullif(max(value) filter (where key='promo_fin'),''))
  from public.settings where key in ('promo_text','promo_active','promo_inicio','promo_fin')
$$;

-- Lo que ve la página. Con cambios = '[]' es lo publicado; con cambios es la vista previa.
create function sinapsis.publico(p_cambios jsonb) returns jsonb language sql stable set search_path = '' as $$
  with p as (
    select coalesce((select c->'nuevo' from jsonb_array_elements(p_cambios) c where c->>'tipo'='promo' limit 1), sinapsis.promo()) x
  ), m as (
    select i.item_id, i.name, i.category,
      coalesce((select (c->>'nuevo')::int from jsonb_array_elements(p_cambios) c where c->>'tipo'='precio' and c->>'item'=i.item_id), i.price) price,
      coalesce((select (c->>'nuevo')::boolean from jsonb_array_elements(p_cambios) c where c->>'tipo'='disponible' and c->>'item'=i.item_id), i.active) active
    from public.menu_items i
  )
  select jsonb_build_object(
    'menu', (select jsonb_agg(jsonb_build_object('id',item_id,'name',name,'category',category,'price',price,'active',active) order by item_id) from m),
    'business', jsonb_build_object('whatsapp',(select value from public.settings where key='whatsapp_pedidos'),
                                   'hours',(select value from public.settings where key='hours_text')),
    'promotions', (select case when (x->>'activa')::boolean and x->>'texto' <> ''
        and sinapsis.hoy() between (x->>'inicio')::date and (x->>'fin')::date
      then jsonb_build_array(jsonb_build_object('title',x->>'texto','startDate',x->>'inicio','endDate',x->>'fin'))
      else '[]'::jsonb end from p))
$$;

create function public.menu_publico() returns jsonb language sql stable security definer set search_path = '' as
$$ select sinapsis.publico('[]'::jsonb) $$;

-- 5) Validación única: todo canal pasa por aquí. Entrada: [{tipo,item?,valor}]
create function sinapsis.normalizar(p jsonb, p_reversa boolean default false) returns jsonb language plpgsql stable set search_path = '' as $$
declare c jsonb; r jsonb := '[]'; i public.menu_items; v_ant jsonb; v_new jsonb; n int; pr jsonb; ini date; fin date; vistos text[] := '{}'; k text;
begin
  if p is null or jsonb_typeof(p) <> 'array' or jsonb_array_length(p) = 0 then raise exception 'No hay cambios.' using errcode='P0001'; end if;
  if jsonb_array_length(p) > 30 then raise exception 'Son demasiados cambios juntos (máximo 30).'; end if;
  for c in select * from jsonb_array_elements(p) loop
    k := (c->>'tipo') || ':' || coalesce(c->>'item','');
    if k = any(vistos) then raise exception 'Hay dos cambios sobre lo mismo. Deje solo uno.'; end if;
    vistos := vistos || k;
    if c->>'tipo' in ('precio','disponible') then
      select * into i from public.menu_items where item_id = c->>'item';
      if not found then raise exception 'Ese platillo no está en el menú.'; end if;
      if c->>'tipo' = 'precio' then
        if jsonb_typeof(c->'valor') <> 'number' or (c->>'valor') !~ '^[0-9]{1,5}$' then raise exception 'El precio de % debe ser un número entero, sin centavos.', i.name; end if;
        n := (c->>'valor')::int;
        if n < 10 or n > 2000 then raise exception 'El precio de % debe estar entre $10 y $2,000.', i.name; end if;
        v_ant := to_jsonb(i.price); v_new := to_jsonb(n);
      else
        if jsonb_typeof(c->'valor') is distinct from 'boolean' then raise exception 'Disponibilidad no válida.'; end if;
        v_ant := to_jsonb(i.active); v_new := c->'valor';
      end if;
      if v_ant <> v_new then
        r := r || jsonb_build_array(jsonb_build_object('tipo',c->>'tipo','item',i.item_id,'nombre',i.name,'anterior',v_ant,'nuevo',v_new,
          'aviso', case when c->>'tipo'='precio' and abs(n - i.price) > i.price * 0.3
            then format('El precio cambia más de 30%%: de $%s a $%s.', i.price, n) end));
      end if;
    elsif c->>'tipo' = 'promo' then
      v_ant := sinapsis.promo(); pr := c->'valor';
      if (pr->>'activa')::boolean then
        if length(trim(coalesce(pr->>'texto',''))) not between 5 and 120 then raise exception 'Escriba la promoción en 5 a 120 letras.'; end if;
        begin ini := (pr->>'inicio')::date; fin := (pr->>'fin')::date; exception when others then raise exception 'Revise las fechas de la promoción.'; end;
        if ini is null or fin is null then raise exception 'La promoción necesita fecha de inicio y de término.'; end if;
        if fin < ini then raise exception 'La promoción termina antes de empezar.'; end if;
        if fin < sinapsis.hoy() and not p_reversa then raise exception 'Esa fecha de término ya pasó.'; end if;
        if fin > ini + 92 then raise exception 'La vigencia máxima es de tres meses.'; end if;
        v_new := jsonb_build_object('texto',trim(pr->>'texto'),'activa',true,'inicio',ini::text,'fin',fin::text);
      else v_new := v_ant || '{"activa":false}'; end if;
      if v_ant <> v_new then
        r := r || jsonb_build_array(jsonb_build_object('tipo','promo','item',null,'nombre','Promoción','anterior',v_ant,'nuevo',v_new,
          'aviso', case when (v_new->>'activa')::boolean and (v_new->>'fin')::date < sinapsis.hoy()
            then 'La vigencia de esta promoción ya terminó: aunque la active, no se mostrará en la página.' end));
      end if;
    else raise exception 'Tipo de cambio no permitido.';
    end if;
  end loop;
  if jsonb_array_length(r) = 0 then raise exception 'Eso ya está así en la página. No hay nada que cambiar.'; end if;
  if not exists (select 1 from jsonb_array_elements(sinapsis.publico(r)->'menu') m where (m->>'active')::boolean) then
    raise exception 'No se puede apagar todo el menú.'; end if;
  return r;
end $$;

create function sinapsis.hash(t text) returns text language sql immutable set search_path = '' as
$$ select encode(sha256(convert_to(coalesce(t,''),'UTF8')),'hex') $$;
create function sinapsis.llave() returns text language sql volatile set search_path = '' as
$$ select encode(extensions.gen_random_bytes(24),'hex') $$;

create function sinapsis.acceso(p_token text) returns sinapsis.accesos language sql stable set search_path = '' as
$$ select a from sinapsis.accesos a where a.token_hash = sinapsis.hash(p_token) and a.activo $$;

create function sinapsis.proponer(p_acceso bigint, p_canal text, p_cambios jsonb, p_texto text, p_seg int, p_msg text, p_rev bigint) returns text
language plpgsql set search_path = '' as $$
declare t text := sinapsis.llave();
begin
  if (select count(*) from sinapsis.solicitudes where acceso_id=p_acceso and creada > now()-interval '1 day') >= 100 then
    raise exception 'Demasiadas solicitudes por hoy.'; end if;
  insert into sinapsis.solicitudes (vista_hash,acceso_id,canal,mensaje_id,texto,cambios,segundos_captura,revierte_a)
  values (sinapsis.hash(t),p_acceso,p_canal,p_msg,left(p_texto,500),sinapsis.normalizar(p_cambios, p_rev is not null),case when p_seg is null then null else greatest(0,least(p_seg,86400)) end,p_rev);
  return t;
end $$;

-- 6) Panel de la dueña
create function public.panel_entrar(p_token text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare a sinapsis.accesos := sinapsis.acceso(p_token);
begin
  if a.id is null then return '{"ok":false,"error":"Este enlace no es válido o fue desactivado."}'; end if;
  return jsonb_build_object('ok',true,'nombre',a.nombre,'tiene_pin',a.pin_hash is not null,'hoy',sinapsis.hoy(),
    'menu',(sinapsis.publico('[]')->'menu'),'promo',sinapsis.promo(),
    'registro',(select coalesce(jsonb_agg(to_jsonb(r) order by r.id desc),'[]') from (
      select g.id,g.quien,g.canal,g.tipo,g.item,g.nombre,g.anterior,g.nuevo,g.cuando,g.revierte_a,
        exists(select 1 from sinapsis.registro z where z.revierte_a=g.id) as revertido
      from sinapsis.registro g where g.tipo in ('precio','disponible','promo') order by g.id desc limit 40) r));
end $$;

create function public.panel_poner_pin(p_token text, p_pin text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare a sinapsis.accesos := sinapsis.acceso(p_token);
begin
  if a.id is null then return '{"ok":false,"error":"Este enlace no es válido o fue desactivado."}'; end if;
  if p_pin !~ '^[0-9]{4}$' or p_pin in ('0000','1111','2222','3333','4444','5555','6666','7777','8888','9999','1234','4321') then
    return '{"ok":false,"error":"Elija 4 números menos fáciles de adivinar."}'; end if;
  update sinapsis.accesos set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf',8)) where id=a.id and pin_hash is null;
  if not found then return '{"ok":false,"error":"Este acceso ya tiene NIP."}'; end if;
  return '{"ok":true}';
end $$;

create function public.panel_proponer(p_token text, p_cambios jsonb, p_texto text default null, p_segundos int default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare a sinapsis.accesos := sinapsis.acceso(p_token);
begin
  if a.id is null then return '{"ok":false,"error":"Este enlace no es válido o fue desactivado."}'; end if;
  return jsonb_build_object('ok',true,'vista',sinapsis.proponer(a.id,'panel',p_cambios,p_texto,p_segundos,null,null));
exception when raise_exception then return jsonb_build_object('ok',false,'error',sqlerrm);
end $$;

create function public.panel_proponer_reversa(p_token text, p_registro bigint) returns jsonb language plpgsql security definer set search_path = '' as $$
declare a sinapsis.accesos := sinapsis.acceso(p_token); g sinapsis.registro;
begin
  if a.id is null then return '{"ok":false,"error":"Este enlace no es válido o fue desactivado."}'; end if;
  select * into g from sinapsis.registro where id=p_registro and tipo in ('precio','disponible','promo');
  if not found then return '{"ok":false,"error":"Ese cambio no existe."}'; end if;
  return jsonb_build_object('ok',true,'vista',sinapsis.proponer(a.id,'panel',
    jsonb_build_array(jsonb_build_object('tipo',g.tipo,'item',g.item,'valor',g.anterior)),'Deshacer el cambio '||g.id,null,null,g.id));
exception when raise_exception then return jsonb_build_object('ok',false,'error',sqlerrm);
end $$;

-- 7) Vista previa y confirmación (misma pantalla para panel y WhatsApp)
create function public.vista_ver(p_vista text) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s sinapsis.solicitudes; a sinapsis.accesos;
begin
  select * into s from sinapsis.solicitudes where vista_hash=sinapsis.hash(p_vista);
  if not found then return '{"ok":false,"error":"Esta vista previa no existe."}'; end if;
  select * into a from sinapsis.accesos where id=s.acceso_id;
  return jsonb_build_object('ok',true,'nombre',a.nombre,'tiene_pin',a.pin_hash is not null,'canal',s.canal,'texto',s.texto,
    'estado',case when s.estado='pendiente' and s.vence<now() then 'vencida' else s.estado end,
    'cambios',s.cambios,'vence',s.vence,'datos',sinapsis.publico(s.cambios));
end $$;

create function public.vista_cancelar(p_vista text) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  update sinapsis.solicitudes set estado='cancelada',resuelta=now() where vista_hash=sinapsis.hash(p_vista) and estado='pendiente';
  return jsonb_build_object('ok',found);
end $$;

create function public.vista_publicar(p_vista text, p_pin text, p_acepta_aviso boolean default false) returns jsonb language plpgsql security definer set search_path = '' as $$
declare s sinapsis.solicitudes; a sinapsis.accesos; c jsonb; act jsonb;
begin
  perform pg_advisory_xact_lock(724001);
  select * into s from sinapsis.solicitudes where vista_hash=sinapsis.hash(p_vista) for update;
  if not found then return '{"ok":false,"error":"Esta vista previa no existe."}'; end if;
  select * into a from sinapsis.accesos where id=s.acceso_id for update;
  if not a.activo then return '{"ok":false,"error":"Este acceso fue desactivado."}'; end if;
  if s.estado<>'pendiente' then return jsonb_build_object('ok',false,'error','Este cambio ya fue '||case s.estado when 'publicada' then 'publicado' else 'cancelado' end||'.'); end if;
  if s.vence<now() then return '{"ok":false,"error":"Esta vista previa venció. Pida el cambio otra vez."}'; end if;
  if a.pin_hash is null then return '{"ok":false,"error":"Primero abra su panel y elija su NIP."}'; end if;
  if a.bloqueado_hasta>now() then return '{"ok":false,"error":"Demasiados intentos. Espere 15 minutos."}'; end if;
  if a.pin_hash <> extensions.crypt(coalesce(p_pin,''),a.pin_hash) then
    update sinapsis.accesos set intentos=case when intentos>=4 then 0 else intentos+1 end,
      bloqueado_hasta=case when intentos>=4 then now()+interval '15 minutes' end where id=a.id;
    return '{"ok":false,"error":"NIP incorrecto. No se publicó nada."}';
  end if;
  update sinapsis.accesos set intentos=0,bloqueado_hasta=null where id=a.id;
  if not coalesce(p_acepta_aviso,false) and exists(select 1 from jsonb_array_elements(s.cambios) x where x->>'aviso' is not null) then
    return '{"ok":false,"error":"Revise y marque el aviso antes de publicar."}'; end if;
  -- Si algo cambió desde que se hizo la vista previa, ya no es lo que la dueña vio.
  for c in select * from jsonb_array_elements(s.cambios) loop
    act := case c->>'tipo' when 'promo' then sinapsis.promo()
      when 'precio' then (select to_jsonb(price) from public.menu_items where item_id=c->>'item')
      else (select to_jsonb(active) from public.menu_items where item_id=c->>'item') end;
    if act is distinct from c->'anterior' then
      return jsonb_build_object('ok',false,'error',(c->>'nombre')||' cambió después de esta vista previa. Pida el cambio otra vez.'); end if;
  end loop;
  for c in select * from jsonb_array_elements(s.cambios) loop
    if c->>'tipo'='precio' then update public.menu_items set price=(c->>'nuevo')::int,updated_at=now() where item_id=c->>'item';
    elsif c->>'tipo'='disponible' then update public.menu_items set active=(c->>'nuevo')::boolean,updated_at=now() where item_id=c->>'item';
    else insert into public.settings(key,value) values
        ('promo_text',c->'nuevo'->>'texto'),('promo_active',c->'nuevo'->>'activa'),
        ('promo_inicio',coalesce(c->'nuevo'->>'inicio','')),('promo_fin',coalesce(c->'nuevo'->>'fin',''))
      on conflict (key) do update set value=excluded.value,updated_at=now();
    end if;
    insert into sinapsis.registro(solicitud_id,quien,canal,tipo,item,nombre,anterior,nuevo,revierte_a)
    values(s.id,a.nombre,s.canal,c->>'tipo',c->>'item',c->>'nombre',c->'anterior',c->'nuevo',s.revierte_a);
  end loop;
  update sinapsis.solicitudes set estado='publicada',resuelta=now() where id=s.id;
  return '{"ok":true}';
end $$;

-- 8) Puerta WhatsApp: solo la llama el servidor (service_role), solo teléfonos registrados.
create function public.puerta_whatsapp(p_telefono text, p_mensaje_id text, p_cambios jsonb, p_texto text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare a sinapsis.accesos;
begin
  select * into a from sinapsis.accesos where telefono=right(regexp_replace(coalesce(p_telefono,''),'\D','','g'),10) and activo;
  if not found then return '{"ok":false,"registrado":false}'; end if;
  if exists(select 1 from sinapsis.solicitudes where mensaje_id=p_mensaje_id) then return '{"ok":true,"registrado":true,"repetido":true}'; end if;
  if p_cambios is null then return jsonb_build_object('ok',true,'registrado',true,'menu',sinapsis.publico('[]')->'menu','promo',sinapsis.promo()); end if;
  return jsonb_build_object('ok',true,'registrado',true,'vista',sinapsis.proponer(a.id,'whatsapp',p_cambios,p_texto,null,p_mensaje_id,null));
exception when raise_exception then return jsonb_build_object('ok',false,'registrado',true,'error',sqlerrm);
end $$;

-- 9) Administración (solo desde el editor SQL de Supabase)
create function sinapsis.crear_acceso(p_nombre text, p_telefono text default null) returns text language plpgsql set search_path = '' as $$
declare t text := sinapsis.llave();
begin
  insert into sinapsis.accesos(nombre,telefono,token_hash) values(p_nombre,p_telefono,sinapsis.hash(t));
  return 'https://autosociomx.github.io/pollo-jhon-metates/panel/#'||t;
end $$;
create function sinapsis.nuevo_enlace(p_nombre text) returns text language plpgsql set search_path = '' as $$
declare t text := sinapsis.llave();
begin
  update sinapsis.accesos set token_hash=sinapsis.hash(t),pin_hash=null,intentos=0,bloqueado_hasta=null where nombre=p_nombre and activo;
  if not found then raise exception 'No hay un acceso activo con ese nombre.'; end if;
  return 'https://autosociomx.github.io/pollo-jhon-metates/panel/#'||t;
end $$;
create view sinapsis.piloto with (security_invoker=true) as
  select s.id as solicitud, a.nombre as quien, s.canal, s.texto, s.estado, s.creada at time zone 'America/Mazatlan' as pedida,
    coalesce(s.segundos_captura,0)+extract(epoch from s.resuelta-s.creada)::int as segundos_total,
    s.revierte_a is not null as es_reversa
  from sinapsis.solicitudes s join sinapsis.accesos a on a.id=s.acceso_id;

-- 10) Permisos: nadie ejecuta nada salvo lo que se enumera.
revoke all on all functions in schema sinapsis from public, anon, authenticated;
revoke all on all tables in schema sinapsis from public, anon, authenticated;
revoke all on function public.menu_publico(), public.panel_entrar(text), public.panel_poner_pin(text,text),
  public.panel_proponer(text,jsonb,text,int), public.panel_proponer_reversa(text,bigint), public.vista_ver(text),
  public.vista_cancelar(text), public.vista_publicar(text,text,boolean), public.puerta_whatsapp(text,text,jsonb,text)
  from public, anon, authenticated;
grant execute on function public.menu_publico(), public.panel_entrar(text), public.panel_poner_pin(text,text),
  public.panel_proponer(text,jsonb,text,int), public.panel_proponer_reversa(text,bigint), public.vista_ver(text),
  public.vista_cancelar(text), public.vista_publicar(text,text,boolean) to anon;
grant execute on function public.puerta_whatsapp(text,text,jsonb,text) to service_role;

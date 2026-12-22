# Sinapsis · Fase 1 · Pollo Jhon Suc. Metates

- **Para:** Miguel y autosocio (Conecta X)
- **Entrega:** Claude
- **Qué sigue:** aplicar la base, publicar la rama, crear el acceso de la dueña y configurar la puerta de WhatsApp

## Vía única de escritura

Solicitud (panel o WhatsApp) → validación en la base → vista previa → NIP de la dueña → publicación → registro con reversa.

Las tablas `menu_items` y `settings` de Supabase son la fuente única. Nadie puede escribir en ellas con la clave pública.

## Orden de puesta en marcha

1. Aplicar `001_sinapsis_fase1.sql` en el proyecto `pollo-jhon`.
2. Unir esta rama a `main`; GitHub Pages publica la página y `/panel/`.
3. En el editor SQL de Supabase, crear el acceso. Devuelve el enlace personal una sola vez:
   `select sinapsis.crear_acceso('Nombre de la dueña', '3110000000');`
   El teléfono son 10 dígitos: el número desde el que ella escribirá a Conecta X.
4. Entregar el enlace solo a la dueña. Ella elige su NIP; Conecta X no lo conoce.

Otras tareas en el editor SQL:

- NIP olvidado o enlace perdido: `select sinapsis.nuevo_enlace('Nombre de la dueña');` El enlace y el NIP anteriores dejan de servir.
- Desactivar un acceso: `update sinapsis.accesos set activo = false where nombre = '...';`
- Medir el piloto: `select * from sinapsis.piloto order by pedida;` Si hubo ayuda de Miguel se anota aparte; la base no puede saberlo.

## Puerta de WhatsApp

El código está en `puerta-whatsapp/` y se probó con mensajes simulados, no con WhatsApp real.

1. La dueña escribe «clásica a 115» al número de Conecta X para dueños.
2. Meta envía el mensaje a la función. Se comprueba la firma de Meta; si no coincide, se rechaza.
3. Se compara el teléfono con los registrados. Si no está, no se responde.
4. El intérprete reconoce precio, agotado, disponible o quitar promoción. Si hay duda, pregunta y no propone nada.
5. La base valida y crea la solicitud. Un mensaje repetido por Meta no la duplica.
6. La dueña recibe el enlace a su vista previa, vigente 24 horas, y publica con su NIP.

WhatsApp nunca publica por sí solo. Muse puede entrar por la misma puerta: redacta el mensaje y la dueña confirma.

### Lo que falta

| Dato | Secreto en Supabase | Quién |
|---|---|---|
| Número de Conecta X para dueños, dado de alta en WhatsApp Business Platform | `WA_PHONE_ID` | Miguel |
| Clave secreta de la app de Meta | `WA_APP_SECRET` | Miguel |
| Token permanente de usuario del sistema | `WA_TOKEN` | Miguel |
| Versión vigente de la Graph API, según el panel de Meta | `WA_GRAPH_VERSION` | Miguel |
| Frase inventada para verificar el webhook | `WA_VERIFY_TOKEN` | Miguel |

Los valores se escriben directo en Supabase (Edge Functions → Secrets), nunca en un chat ni en este repositorio, que es público.
Después se despliega la función `puerta-whatsapp` con `verify_jwt` desactivado (la autenticación es la firma de Meta), se registra su dirección como webhook y se suscribe el campo `messages`.

Límites de esta fase: solo texto, sin notas de voz ni fotos. Una promoción nueva se captura en el panel, porque necesita fechas.

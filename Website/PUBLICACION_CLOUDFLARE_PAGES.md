# Publicación gratuita recomendada: Cloudflare Pages

Estado: **paquete listo, no publicado**. No se ha abierto ninguna cuenta.
La vista previa en Muse no sustituye a la web pública.

## Recomendación

Cloudflare Pages gratuito como primera opción: encaja con la futura API
Workers + D1 + R2 en el mismo proveedor, sirve la web estática por HTTPS,
permite dominio propio y no obliga a cambiar de plataforma cuando haya
formulario/API. Verificar límites y condiciones vigentes en el momento del alta.

## Comparativa breve (verificar al alta)

| Opción | Encaje para vender ZeroDeploy | Límite/riesgo principal |
|---|---|---|
| **Cloudflare Pages** | Recomendada. Estática + dominio propio + misma casa que Workers/D1/R2. | Requiere cuenta Cloudflare; dominio propio opcional de pago. |
| Netlify | Buena experiencia y formularios, uso comercial posible. | Plan gratuito por créditos: despliegues/tráfico comparten bolsa y puede pausar al agotarla. |
| Vercel Hobby | Muy buena plataforma técnica. | Hobby es personal/no comercial; para vender tocaría plan de pago. |
| GitHub Pages | Simple si ya hay repo público. | No está pensado para negocio/e-commerce; límites de tamaño/tráfico y menos control. |

## Paquete listo

En esta carpeta: `index.html`, `styles.css`, `script.js`, `favicon.svg`,
`_headers` y `robots.txt`. También se genera
`~/workspace/ZeroDeploy-Website-CloudflarePages.zip` con solo esos archivos
públicos. La página lleva `noindex, nofollow` y `robots.txt` bloquea indexación
mientras sea borrador; el formulario es demostración y no envía datos.

## Pasos exactos cuando Teo apruebe

1. Teo aprueba: publicar, nombre/marca, precios en validación o definitivos,
   y si se empieza con subdominio gratuito `*.pages.dev` o dominio propio.
2. Teo crea o autoriza la cuenta de Cloudflare a su nombre/entidad. Muse no
   debe crearla ni guardar su contraseña; acceso mediante invitación/roles si
   Cloudflare lo permite o sesión guiada.
3. Crear proyecto Pages por subida directa del ZIP/carpeta o conexión Git.
   Sin comando de build; directorio de salida: raíz del paquete.
4. Revisar la URL `*.pages.dev`: móvil/escritorio, enlaces, FAQ, precios,
   aviso de piloto y que el formulario siga marcado como demo hasta conectar
   un canal real.
5. Dominio propio opcional: comprar/transferir dominio solo con aprobación y
   presupuesto de Teo; añadirlo en Pages, crear DNS según indique Cloudflare,
   esperar HTTPS y redirigir `www`/apex a la versión canónica.
6. Antes de abrir a buscadores: retirar `noindex`, cambiar `robots.txt`,
   añadir canónica/`og:url`, privacidad/cookies si aplica, datos legales de la
   entidad vendedora y canal real de contacto/piloto.
7. Publicar y comprobar HTTPS, cabeceras, 404, rendimiento y que no hay
   afirmaciones comerciales sin validar.

## Coste inicial

- Pages gratuito: 0 €/mes para esta landing estática, según plan vigente al alta.
- Subdominio `*.pages.dev`: 0 €, suficiente para validar.
- Dominio propio: coste anual del registrador, solo si Teo lo aprueba.
- Formulario, correo, analítica y API pueden añadir coste o límites después;
  no activar nada de pago sin aprobación.

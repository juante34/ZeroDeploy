# ZeroDeploy — Landing comercial (borrador local)

Web estática de una sola página, en español, sin dependencias externas ni CDN.
**No está publicada.** No publicar, no contratar dominio/proveedor y no activar
formulario ni analítica sin aprobación expresa de Teo.

## Archivos

| Archivo | Descripción |
| --- | --- |
| `index.html` | Landing USB-primero: propuesta, cómo funciona, comparativa Free vs Pro, segmentación, seguridad/licencias, precios en validación, límites honestos, FAQ (OSDCloud/NTLite/iiDeploy) y llamada a piloto. Datto/RMM solo como fase 2 separada, fuera de la herramienta USB. v5: perfiles guardables (duplicar/exportar/importar) y catálogo de drivers OEM Pro, marcados en validación. |
| `styles.css` | Estilos responsive y accesibles (foco visible, contraste, `prefers-reduced-motion`). |
| `script.js` | Mínimo: navegación móvil accesible, formulario demo sin envío y año del pie. Sin analítica ni llamadas de red. |
| `favicon.svg` | Favicon local simple (letra Z propia, sin marcas de terceros). |
| `LEGAL-CHECKLIST.md` | Checklist de afirmaciones a revisar antes de publicar. |
| `README.md` | Este documento. |

## Verla en local

Abre `index.html` en el navegador, o sirve la carpeta con cualquier servidor
estático local, por ejemplo:

```bash
cd ~/workspace/zerodeploy-commercial/Website
python3 -m http.server 8000
# http://localhost:8000
```

No requiere compilación ni instalación de paquetes.

## Estado actual (borrador)

- `<meta name="robots" content="noindex, nofollow">` activo a propósito, para
  que una subida accidental a un entorno de pruebas no se indexe.
- Sin URL canónica ni `og:url`: falta el dominio aprobado.
- Formulario del piloto **de demostración**: no envía ni guarda datos y lo
  indica visiblemente. No hay dirección de correo real ni `mailto:` activo.
- Posicionamiento **USB primero** (aprobado por Teo 2026-12-24): talleres,
  técnicos, MSP pequeños e IT. Datto/RMM aparece solo como fase 2 del roadmap.
- Modelo **Free vs Pro**: Free = Windows desatendido USB, nombre de equipo,
  usuario local, apps predefinidas/winget en WinPE, 1 perfil, marca
  ZeroDeploy, 10 despliegues por USB/perfil. Pro = dominio, scripts/
  instaladores personalizados, perfiles guardables por cliente, marca blanca, USB
  proveedor/usuario con límites, catálogo de drivers OEM y drivers propios (v5 en validación). Salvar/restaurar datos:
  en el producto, pendiente de validación en laboratorio. Informes formales:
  roadmap (hoy registro en vivo + archivo de estado). BitLocker no se
  promete: no se activa ni se gestiona.
- Precios marcados como **hipótesis en validación**: Free 0 €, Pro técnico
  199 €/año (rango a contrastar 149–249 €/año) y Pro MSP 499 €/año o
  paquetes. No es oferta vinculante ni precio cerrado.
- Sin logos ni marcas de terceros como propias; las menciones a Microsoft,
  Windows, Intune, Autopilot, Datto, OSDCloud, NTLite e iiDeploy son
  descriptivas, con aviso de no afiliación en el pie. La FAQ comparativa no
  copia textos de terceros ni afirma superioridad no demostrada.
- Sin enlaces externos: solo anclas internas y archivos locales.

## Checklist de publicación (cuando Teo apruebe)

1. **Aprobación**: Teo aprueba dominio, proveedor de alojamiento y texto final.
2. **Dominio y HTTPS**: configurar dominio, certificado TLS y redirección a HTTPS.
3. **SEO**: retirar `noindex, nofollow`; añadir `<link rel="canonical">` y
   `og:url` con el dominio real; valorar `sitemap.xml` y `robots.txt`.
4. **Formulario real**: conectar a un destino aprobado (correo o CRM), con
   información de privacidad previa (responsable, finalidad, derechos),
   consentimiento cuando aplique y protección antispam. Retirar los avisos
   de «demostración».
5. **Legal**: completar `LEGAL-CHECKLIST.md`; añadir aviso legal, política de
   privacidad y, si se usan cookies/analítica, política y banner de cookies.
6. **Precios**: sustituir la hipótesis por precios aprobados o mantener el
   aviso de validación; indicar impuestos y condiciones.
7. **Accesibilidad y QA**: probar en móvil y escritorio, navegación con
   teclado, lector de pantalla básico, y enlaces internos.
8. **Analítica** (solo si Teo la aprueba): herramienta elegida por él, con
   consentimiento si procede. Por defecto, ninguna.

## Notas de contenido

- Segmentación honesta incluida: si Intune + Autopilot ya está bien montado,
  ZeroDeploy no se presenta como producto principal.
- No se prometen resultados garantizados; los beneficios se describen como
  objetivos en validación y hay una sección de límites honestos.
- Seguridad: se describen principios de diseño, sin certificaciones ni
  garantías no verificadas.


## Publicación gratuita recomendada

Ver `PUBLICACION_CLOUDFLARE_PAGES.md`: paquete Cloudflare Pages listo, comparativa y pasos que requieren aprobación/cuenta de Teo. No publicar sin su OK.

# RIESGOS LEGALES E IP — ZeroDeploy

> ⚠️ **Esto no es asesoramiento legal, fiscal ni de licencias.** Es una lista interna de riesgos y preguntas para llevar a un abogado/asesor cualificado en España/UE antes de vender. Nada de lo aquí escrito autoriza a usar código, marcas ni licencias de terceros.
> Roles: Teo decide y firma; Muse prepara preguntas y documentación. No contactar a empresas ni publicar sin OK de Teo.

## 1. Propiedad del código creado en el trabajo (riesgo nº 1)

- El prototipo actual nació en el entorno laboral de Teo. En España, el software creado por un empleado en el ejercicio de sus funciones puede pertenecer al empleador salvo pacto contrario (reglas de propiedad intelectual y contrato laboral a revisar).
- **Antes de vender:** determinar titularidad real: contrato, convenio, políticas internas, uso de equipos/tiempo/datos de la empresa, y si la herramienta se creó por encargo o iniciativa propia.
- Opciones a validar con abogado: (a) permiso/cesión escrita de la empresa, (b) licencia de uso, (c) **reescritura limpia** (clean-room) fuera del trabajo, sin copiar código, scripts, textos ni datos de la empresa, con registro fechado de autoría, (d) no comercializar esa base.
- Mientras tanto: no copiar código de la empresa a este proyecto, no usar datos/clientes/dominio de la empresa en demos, no incluir secretos ni información interna en documentación comercial.
- Guardar evidencia de desarrollo independiente (repo con historial, fechas, decisiones) sin mezclarla con activos del empleador.

## 2. WinPE / ADK / Windows

- WinPE y el ADK de Microsoft tienen términos de licencia propios: revisar si permiten redistribuir WinPE, en qué escenarios (despliegue, recuperación) y con qué requisitos; no asumir que «se puede meter en un USB y vender».
- Windows: cada equipo necesita su licencia válida; ZeroDeploy no debe incluir claves, imágenes con licencia ajena ni facilitar activación indebida. Definir quién aporta la imagen/ISO y con qué derechos (OEM, volumen, retail).
- Revisar con asesor/licenciamiento Microsoft: redistribución de componentes, uso comercial, marcas y logos, y compatibilidad con programas para partners si aplica.
- Diseño prudente hasta aclararlo: que el cliente aporte su imagen/licencias y ZeroDeploy solo orqueste, documentándolo en términos/EULA.

## 3. Apps de terceros y winget

- Cada app instalada (navegadores, utilidades, agentes RMM, etc.) tiene su licencia: redistribución, instalación silenciosa, uso comercial y descarga desde el origen oficial pueden estar limitados.
- winget / repositorios de paquetes: revisar términos del servicio y de cada manifiesto; no republicar instaladores si la licencia no lo permite; preferir descarga desde el origen oficial en tiempo de despliegue.
- Mantener un inventario: app, versión, origen, licencia, ¿redistribuible?, ¿instalación silenciosa permitida?, fecha de revisión.
- No incluir software pirata, cracks, claves ni desactivación de protecciones.

## 4. Marcas y nombre

- «ZeroDeploy» y cualquier logo: buscar marcas registradas (OEPM/EUIPO), dominios y nombres de productos similares en IT antes de invertir en web/firma.
- No usar marcas de Microsoft, Datto, PCSM u otros en nombre/logo ni sugerir afiliación; uso nominativo descriptivo («compatible con…») solo si es veraz y revisado.
- Si hay conflicto, cambiar nombre pronto es más barato que tras lanzar.

## 5. Privacidad, logs y telemetría

- RGPD/LOPDGDD: definir responsable/encargado del tratamiento, base jurídica, finalidad, retención y derechos; política de privacidad y, si aplica, DPA con clientes MSP (que a su vez tratan datos de sus clientes).
- Logs de despliegue pueden contener nombres de equipo/usuario, dominio, IPs, números de serie: minimizar, redactar, cifrar en tránsito/reposo, retención corta (ver `SOPORTE.md`).
- Telemetría: por defecto **ninguna**; si se añade, opt-in informado, datos mínimos, sin contenido de cliente, y opción de desactivar sin perder funciones esenciales (especialmente USB sin red).
- Web/analítica/cookies: consentimiento cuando aplique; preferir analítica sin cookies si basta.
- Transferencias fuera de la UE (proveedores cloud/pago): revisar región, cláusulas y subencargados antes de contratar.

## 6. Seguridad

- El producto particiona, formatea e instala: un fallo puede borrar datos. Avisos claros, confirmaciones, detección de disco objetivo, modo laboratorio, logs y pruebas de regresión son también mitigación legal.
- Cadena de suministro: firma de código, hashes de artefactos, repo privado con 2FA, dependencias revisadas, actualizaciones firmadas, canal de divulgación de vulnerabilidades.
- Licencias/activación: no guardar secretos en el cliente USB de forma extraíble sin asumirlo; límites de uso/fecha son disuasorios, no garantía anticopia.
- Incidentes: plan de respuesta y notificación (clientes/autoridad si aplica) definido antes de vender.

## 7. Contratos, EULA y SLA

- Términos de venta, EULA/licencia de uso (alcance, puestos, despliegues, ingeniería inversa, terminación), política de reembolso y de soporte.
- Limitación de responsabilidad, exclusión de daños indirectos y obligación de copias previas del cliente: redactar con abogado; las cláusulas abusivas frente a consumidores pueden ser nulas — definir si se vende solo B2B.
- SLA: por defecto **ninguno** (objetivos no garantizados en `SOPORTE.md`); cualquier SLA/penalización lo firma Teo tras valorar coste.
- Pilotos: acuerdo breve escrito (alcance, precio, datos, salida) antes de desplegar en clientes del MSP.

## 8. Impuestos y facturación

- Alta como autónomo o sociedad, epígrafe, IVA español y ventas UE (OSS / inversión del sujeto pasivo B2B con VAT válido), ventas fuera de UE, facturación electrónica y conservación.
- Stripe vs. merchant of record cambia quién factura y recauda IVA (ver `PROVEEDORES_Y_CUENTAS.md`); decidir con gestoría antes de abrir cobro.
- Compatibilidad con empleo actual de Teo: pluriactividad, cláusula de exclusividad/no competencia y conflicto de interés con su empresa — revisar contrato antes de vender a MSP/talleres.

## 9. Preguntas para el asesor (llevar a la primera sesión)

1. ¿De quién es el prototipo y qué documento necesito (permiso, cesión o reescritura limpia) para vender sin riesgo?
2. ¿Puedo redistribuir WinPE/ADK en un USB comercial y en un componente RMM? ¿En qué condiciones?
3. ¿Qué debe aportar el cliente (imagen, licencias) y qué puedo orquestar yo?
4. ¿El nombre ZeroDeploy es registrable y usable en España/UE?
5. ¿Qué textos mínimos necesito para piloto pagado B2B: términos, EULA, privacidad, DPA, reembolso?
6. ¿Autónomo o sociedad, y cómo facturo a España/UE/resto con Stripe vs. MoR?
7. ¿Mi contrato laboral permite esta actividad y vender a este segmento?

## 10. Puertas duras

No vender, no cobrar pilotos y no publicar descargas hasta resolver, como mínimo: titularidad del código (§1), WinPE/Windows (§2) y textos/privacidad básicos (§5, §7). La validación por entrevistas (`VALIDACION_MSP.md`) puede avanzar sin vender el producto.

# Revisión de ZeroDeploy — 2026-12-24

Revisión del ZIP de código fuente compartido por Teo. No se ejecutó ningún
script del proyecto. Los binarios e imágenes grandes no venían en el ZIP.

## Lo que ya tienes

Esto no es un script suelto: es una suite con dos productos en uno.

- **Builder WPF (.NET 8)** con modos USB y Datto, marca blanca, catálogo de
  aplicaciones, descarga/importación de imagen de Windows, construcción de
  WinPE, creación de USB y exportación del paquete Datto.
- **UI post-instalación WPF (.NET 8)** bloqueada durante el despliegue, con
  instaladores locales, winget/Chocolatey, diálogo de unión a dominio y
  comprobación de red/Wi-Fi.
- **Motor Datto**: componente PowerShell que descarga o usa el pack adjunto,
  prepara el equipo en Windows vivo y programa el arranque único en WinPE.
- **Motor WinPE offline**: aplica la imagen, inyecta drivers exportados y
  deja el equipo en la fase post-instalación.
- **USB arrancable** generado desde el mismo Builder.
- Instaladores Inno Setup separados para USB, Datto y versión genérica.

La arquitectura de preparar todo antes de reiniciar y usar WinPE offline es
sólida: evita depender de red y drivers dentro de WinPE.

## El problema comercial que señalabas, confirmado en el código

Tu intuición es correcta. Hoy el valor está demasiado expuesto:

- El componente de Datto es PowerShell legible.
- El pack descargable contiene scripts legibles de staging, WinPE y
  post-instalación.
- El Builder orquesta scripts PowerShell externos; quien tenga el Builder
  puede leer la lógica completa.
- No se ha visto validación de licencia, créditos, caducidad, firma de
  paquetes ni verificación de hash/firma antes de ejecutar el pack descargado.
- La URL del pack puede ser pública o firmada, pero el ZIP en sí no está
  protegido por licencia.

Por tanto, vender hoy el ZIP o el Builder tal cual sería vender comodidad,
no un producto defendible.

## Riesgos urgentes antes de compartir o vender nada

Se han detectado secretos y datos específicos de empresa dentro del código y
la configuración compartidos. No se reproducen aquí.

1. Hay una credencial de agente de inventario escrita en un script.
2. Hay un patrón predecible de clave de BitLocker basado en datos del equipo.
3. Hay contraseñas locales en texto plano en el `unattend.xml`.
4. Hay un PIN de salida por defecto en código y configuración.
5. Hay marca, dominio, perfiles VPN, instaladores y configuración de empresa
   mezclados con el producto genérico.
6. La contraseña de dominio introducida por el técnico se transforma en un
   script generado; Base64 no es cifrado.

Acciones recomendadas:

- Rotar cualquier credencial que haya salido del entorno interno.
- Sacar todos los secretos del código y de los paquetes generados.
- Separar de forma estricta `Core`, `Presets/Generic` y perfiles privados de
  cliente/empresa.
- No incluir PDB, assets de empresa ni instaladores corporativos en la
  edición comercial.
- Confirmar propiedad y permiso de venta de lo creado en el trabajo antes de
  comercializarlo.

## Qué parte puede ser producto

### USB compilado

Es la vía más rápida a un producto vendible, pero hay que cerrar el paquete:

- Builder comercial sin scripts externos legibles con lógica clave.
- Motor WinPE compilado y firmado, no `Apply-*.ps1` en claro.
- Perfil de cliente firmado, con caducidad y límite de usos.
- Activación online o créditos offline de corta duración.
- Actualizador del USB y registro de despliegues.
- Instalador firmado para evitar avisos de SmartScreen.

Aun así, un técnico avanzado podrá inspeccionar el USB. La defensa es el
coste de replicar y mantener todo el flujo, no el secreto absoluto.

### Datto/RMM premium

El componente actual debería convertirse en un bootstrap mínimo:

1. Recibe variables de Datto.
2. Valida licencia y crédito contra una API ligera.
3. Descarga motor y perfil firmados con token de un solo uso.
4. Verifica firma y hash.
5. Ejecuta el staging compilado.
6. Devuelve resultado y logs al RMM.

Así, copiar el componente de Datto no da el producto. La nube solo valida,
entrega el payload firmado y registra el despliegue; Windows sigue
descargándose desde Microsoft.

## Orden de trabajo recomendado

1. **Limpiar secretos y separar empresa/genérico.** Sin esto no se comparte.
2. **Congelar el flujo que ya funciona** y probarlo en VM y en 2-3 modelos
   reales: UEFI, BitLocker, Wi-Fi, NVMe/VMD, poco espacio y sin partición D.
3. **Compilar el motor**: staging y aplicación WinPE como ejecutables firmados;
   PowerShell solo como lanzador mínimo o para instaladores del cliente.
4. **Licencias mínimas**: créditos, caducidad y perfiles firmados. Primero
   USB; después API ligera para RMM.
5. **Validar precio** con MSP/talleres antes de construir panel completo.
6. **Endurecer seguridad**: firma de código, hash del pack, confirmación de
   disco/equipo, logs por fases y aborto seguro antes de formatear.

## Veredicto

ZeroDeploy ya tiene lo difícil: un flujo completo USB + RMM + WinPE offline +
post-instalación con marca blanca. Lo que falta para venderlo no es más
funcionalidad; es **empaquetado, licencias, limpieza de secretos y separación
del perfil de empresa**. Tu idea del USB compilado es la ruta comercial más
corta, y el RMM con bootstrap + validación online sería la versión premium.

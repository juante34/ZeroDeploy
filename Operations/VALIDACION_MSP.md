# VALIDACIÓN TALLERES / TÉCNICOS / MSP — ZeroDeploy (USB primero)

> Plan para validar con **10 MSP/talleres** antes de construir la versión comercial completa.
> Regla: **no contactar a nadie** hasta que Teo apruebe lista, guion y canal. Sin datos reales en este documento.

## 1. Objetivo e hipótesis

Validar el **giro USB-primero aprobado por Teo (2026-12-24)**: si talleres,
técnicos, MSP pequeños e IT pagarían Pro por un USB desatendido generado
desde un configurador gráfico, con perfiles guardables por cliente, marca blanca, catálogo de drivers OEM (Pro),
dominio, scripts propios y USB proveedor/usuario con límites. Datto/RMM es fase 2 separada, fuera de la herramienta USB, y
fase 2: solo se pregunta como interés futuro, no se vende ni se demo.

Modelo a contrastar: **Free** (Windows desatendido USB, nombre de equipo,
usuario local, apps predefinidas/winget en WinPE, 1 perfil, marca
ZeroDeploy, 10 despliegues por USB/perfil) vs **Pro** (dominio, scripts/
instaladores personalizados, perfiles por cliente, marca blanca, USB con
límites, drivers propios; salvar/restaurar datos pendiente de validación
en laboratorio; informe formal en roadmap; BitLocker no se gestiona).
Precios hipótesis, no cerrados: Pro técnico **199 €/año** (rango
149–249 €/año), Pro MSP **499 €/año** o paquetes.

Hipótesis a contrastar (no asumir):
- H1: El despliegue manual les cuesta ≥1 h por equipo o les bloquea taller/campo.
- H2: Prefieren USB «que no enseña nada» frente a scripts visibles replicables.
- H3: Free (10 despliegues/1 perfil) basta para probar y Pro se paga por
  dominio/marca blanca/perfiles/USB delegable, no por el instalador básico.
- H4: 199 €/año técnico y 499 €/año MSP caen en «justo» (no barato/caro).
- H5: Frente a OSDCloud gratuito, el valor pagable es empaquetado gráfico,
  perfil firmado delegable, marca blanca y soporte; quien ya domina
  PowerShell/OSDCloud no es cliente.
- H6: La firma de código / no saltar SmartScreen es requisito para usarlo en clientes.

## 2. Perfil objetivo (10 entrevistas)

- 4 talleres/servicios técnicos que reinstalan en banco y/o a domicilio con USB.
- 3 MSP pequeños (2–30 técnicos) que preparan/entregan equipos a clientes.
- 2 técnicos independientes y 1 IT interno que reinstale con frecuencia.
- Quien decide o usa a diario: técnico senior, responsable de taller, dueño-operador.
- Excluir: grandes empresas con SCCM/Intune maduro (otro segmento), particulares.
- Reclutamiento (tras OK de Teo): red de Teo, comunidades IT, proveedores locales. Sin spam; invitación breve con consentimiento para tomar notas.

## 3. Guion de entrevista (20–30 min)

**Apertura (2 min):** «Estamos evaluando una herramienta de despliegue de Windows para MSP/talleres. No te vendo nada hoy; quiero entender tu proceso. ¿Puedo tomar notas? 25 minutos.»

**Proceso actual (8 min):**
1. ¿Cuántos equipos reinstalas/despliegas al mes? ¿Nuevos, averías, migraciones?
2. Cuéntame el último despliegue, paso a paso. ¿Dónde se fue el tiempo?
3. ¿Qué usas hoy: USB, scripts, OSDCloud, NTLite, iiDeploy, MDT/Intune, imagen clonada? ¿Qué falla más (drivers, red, apps, activación)?
4. ¿Cuánto tardas por equipo de principio a fin, y cuánto es espera vs. trabajo manual?
5. ¿Qué pasa cuando lo hace un técnico junior o un tercero fuera del taller?

**Dolor y coste (5 min):**
6. ¿Qué despliegue te salió mal últimamente? ¿Coste en horas/visitas?
7. Si pudieras eliminar una parte del proceso, ¿cuál?
8. ¿Qué te impide delegar esto o entregarlo en USB a un cliente/proveedor?

**Concepto (5 min, sin demo todavía):** describir en 30 segundos: configurador gráfico → USB desatendido con tu perfil; Free con 10 despliegues y marca ZeroDeploy, Pro con dominio, marca blanca, perfiles por cliente y USB proveedor/usuario con límites. Datto/RMM solo como fase 2 futura.
9. ¿Qué parte te encaja y cuál no? ¿Free te basta o necesitas Pro? ¿Por qué función exacta pagarías?
10. ¿Qué tendría que cumplir para probarlo en un equipo real? (firma, registro/logs, sin nube, dominio, drivers, salvar datos, etc.)
11. Si usas OSDCloud/NTLite/iiDeploy: ¿qué te haría cambiar o complementar, y qué no? (anotar literal; no denigrar alternativas)

**Precio (5 min, §4).** **Cierre (2 min):** «Si hacemos un piloto pagado pequeño con [condición], ¿entrarías? ¿Quién más debería verlo?» Pedir permiso para recontactar.

No guiar respuestas, no defender el producto, anotar frases literales y números (equipos/mes, minutos/equipo).

## 4. Preguntas de precio

- «¿Cómo pagas hoy herramientas parecidas: por técnico, por equipo, por uso, licencia única?»
- «Si te ahorrara [X min] por equipo en [N] equipos/mes, ¿qué precio mensual te parecería **barato / justo / caro / impensable**?» (Van Westendorp simplificado; registrar las 4 cifras.)
- Contrastar la hipótesis concreta: «Pro técnico 199 €/año (estamos entre 149 y 249); Pro MSP/equipo 499 €/año o paquetes por técnicos. ¿Barato, justo, caro o impensable? ¿Qué debería incluir?»
- Contrastar modelos: (a) anual por técnico, (b) anual por taller/MSP o paquetes, (c) paquetes de despliegues USB. Registrar si el límite Free de 10 despliegues/1 perfil parece justo para probar.
- «¿Qué incluye sí o sí ese precio: soporte, actualizaciones, firma, multi-cliente?»
- «¿Quién aprueba ese gasto y con qué umbral necesitas factura/presupuesto?»

No negociar ni prometer precio final; es investigación.

## 5. Demo (solo tras la entrevista, 10 min máx.)

1. Configurador: perfil Free → generar USB; después perfil Pro con marca blanca/dominio/scripts (2 min).
2. USB en equipo de laboratorio: arranque WinPE → despliegue → primer inicio con apps (grabación acelerada si el tiempo real no cabe).
3. USB proveedor/usuario con límite de usos/fecha: qué ve el tercero y qué pasa al agotarlo.
4. Registro en vivo/archivo de estado y qué ocurre si falla a mitad. Sin prometer informe formal (roadmap) ni BitLocker.
Preguntar tras cada bloque: «¿Esto encaja con tu flujo? ¿Qué sobra/falta?» Nada de datos de empresa en la demo.

## 6. Criterios de piloto pagado

Un piloto cuenta como validación solo si cumple **todos**:
- Paga algo real (aunque sea simbólico) con factura/recibo del canal que Teo apruebe; gratis = interés, no validación.
- Despliega en ≥5 equipos reales (o ≥3 si es taller pequeño) en ≤30 días.
- Mide tiempo antes/después por equipo y reporta fallos con logs redactados.
- Una persona responsable y una sesión de cierre de 20 min.
- Condiciones escritas: alcance, soporte horario laboral sin SLA, sin promesa de funciones, salida/reembolso según política aprobada por Teo.

**Señal para seguir:** ≥3 de 10 pilotos pagados o ≥5 compromisos firmados de piloto con precio aceptado. **Señal para pivotar:** nadie paga pero todos piden otra cosa concreta (anotarla). **Señal para parar:** <2 pilotos y precio justo por debajo del coste de soporte/firma.

## 7. Métricas

| Métrica | Meta orientativa |
|---|---|
| Entrevistas completadas | 10 (4 talleres + 3 MSP + 2 técnicos + 1 IT interno) |
| Equipos/mes mediano del segmento | Registrar, sin meta |
| Minutos manuales/equipo hoy vs. con ZeroDeploy | Reducción ≥40 % en piloto |
| Precio «justo» mediano (modelo preferido) | Registrar rango |
| Pilotos pagados / entrevistados | ≥3/10 |
| Despliegues piloto sin intervención de soporte | ≥80 % |
| Motivo nº 1 de rechazo | Clasificado (precio, firma, nube, confianza, flujo) |

## 8. Hoja de registro (ejemplo sin datos reales)

Plantilla CSV — copiar a la hoja que Teo apruebe; no rellenar con datos reales en este repo hasta definir dónde se guarda (privacidad).

```csv
id,fecha,segmento,tamano_tecnicos,equipos_mes,min_manual_equipo,metodo_actual,dolor_principal,interes_usb,interes_pro,interes_rmm_fase2,precio_barato,precio_justo,precio_caro,modelo_preferido,requisito_clave,piloto_pagado,notas
EJ-01,2026-01-01,MSP,5,20,60,USB+scripts,drivers,alto,medio,10,25,60,suscripcion_tecnico,firma_codigo,pendiente,"ejemplo ficticio"
EJ-02,2026-01-01,Taller,2,15,75,USB manual,apps,alto,bajo,5,15,40,paquete_usos,sin_nube,no,"ejemplo ficticio"
```

Columnas en tabla (mismo contenido, para leer sin CSV):

| id | segmento | equipos/mes | min/equipo | dolor principal | USB/Pro | precio justo | modelo | piloto pagado |
|---|---|---|---|---|---|---|---|---|
| EJ-01 | MSP | 20 | 60 | drivers | alto/medio | 25 | suscripción/técnico | pendiente |
| EJ-02 | Taller | 15 | 75 | apps | alto/bajo | 15 | paquete de usos | no |

## 9. Decisiones de Teo antes de empezar

Lista de 10 contactos y canal, quién entrevista, incentivo si lo hay, precio de piloto a ofrecer (hipótesis 199/499 €/año a contrastar, no cerrada), y dónde se guardan notas (con consentimiento). Sin su OK, este plan no se ejecuta ni se contacta a nadie.

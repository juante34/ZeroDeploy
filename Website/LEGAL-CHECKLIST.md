# Checklist legal de afirmaciones — ZeroDeploy (borrador)

Revisar cada punto antes de publicar. Esta checklist es una guía interna de
trabajo, **no asesoramiento legal**. Ante la duda, consultar con un profesional.

## Afirmaciones de producto

- [ ] Cada función descrita existe o está marcada como prevista/en validación
      (USB taller/proveedor/usuario, límites firmados, marca blanca, dominio,
      scripts personalizados, drivers en el paquete).
- [ ] Datto/RMM aparece solo como fase 2 del roadmap, nunca como función actual.
- [ ] Salvar/restaurar datos se describe como pendiente de validación en
      laboratorio; informes formales como roadmap (hoy: registro en vivo y
      archivo de estado). BitLocker no se promete: no se activa ni gestiona.
- [ ] La división Free/Pro y el límite Free (10 despliegues por USB/perfil,
      1 perfil, marca ZeroDeploy) coinciden con lo implementado en el Builder.
- [ ] Ninguna frase promete resultados garantizados (tiempos, éxito del
      despliegue, ahorro concreto) sin datos que lo respalden.
- [ ] Los beneficios se formulan como objetivos o posibilidades
      («puede evitar…», «pensado para…»), no como hechos medidos.
- [ ] La sección de límites honestos sigue presente y actualizada.
- [ ] La segmentación honesta se mantiene: con Intune + Autopilot bien
      implantado, no se presenta como producto principal.

## Marcas de terceros

- [ ] Sin logos de Microsoft, Datto, OSDCloud, NTLite, iiDeploy ni otros terceros.
- [ ] Las menciones nominativas son solo descriptivas (entornos de uso).
- [ ] El aviso de no afiliación del pie sigue presente.
- [ ] Ninguna frase sugiere patrocinio, respaldo o partnership no existente.
- [ ] La FAQ comparativa (OSDCloud gratuito, NTLite, iiDeploy) es honesta:
      sin copiar textos de terceros, sin denigrar y sin afirmar superioridad
      no demostrada; reconoce cuándo la alternativa basta.

## Seguridad

- [ ] No se anuncian certificaciones (ISO, SOC, ENS…) que no se tengan.
- [ ] No se garantizan cifrado, firma o controles concretos hasta verificar
      que están implementados; mientras tanto, «principios de diseño».
- [ ] Sin afirmaciones absolutas tipo «100 % seguro» o «imposible de hackear».

## Licencias

- [ ] Queda claro que no se incluyen licencias de Windows ni de terceros.
- [ ] La activación se atribuye a la licencia válida de cada equipo y a las
      condiciones de Microsoft.
- [ ] Se recuerda la copia de seguridad previa antes de reinstalar.

## Precios Free/Pro

- [ ] Mientras sean hipótesis, «precios en validación» es visible junto a
      cada cifra y se indica que no es oferta vinculante.
- [ ] Impuestos indicados (incluidos/excluidos) cuando haya precios reales.
- [ ] Hipótesis visibles junto a cada cifra: Pro técnico 199 €/año (rango
      149–249 €/año) y Pro MSP 499 €/año o paquetes, sin impuestos, no cerrado.
- [ ] Qué cuenta como despliegue en el límite Free/Pro (incluidos intentos
      fallidos: el uso se reserva al confirmar el borrado) está definido y
      publicado antes de cobrar.
- [ ] Sin cargos, renovaciones ni permanencias ocultas en el texto comercial.

## Formulario y privacidad

- [ ] En borrador: el formulario no envía ni guarda datos y lo dice.
- [ ] Al activarlo: responsable del tratamiento, finalidad, base jurídica,
      conservación y derechos informados antes del envío.
- [ ] Consentimiento explícito si se usa para comunicaciones comerciales.
- [ ] Aviso legal y política de privacidad publicados y enlazados.
- [ ] Cookies/analítica solo con la configuración y consentimiento debidos.

## Publicación

- [ ] Dominio y proveedor aprobados por Teo antes de subir nada.
- [ ] `noindex, nofollow` retirado solo en el momento de publicar.
- [ ] Canónica y `og:url` con el dominio real.
- [ ] Revisión final del texto completo por Teo.

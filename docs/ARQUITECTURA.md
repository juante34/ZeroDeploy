# Arquitectura

Monorepo: Builder WPF, UI postinstalación, DeployEngine WinPE, Drivers, CloudApi de licencias, Website, Installer, Tests, Operations y Fase2 Datto separado.

Flujo USB: Builder crea perfil firmado y USB GPT UEFI; WinPE verifica manifiesto/perfil/límites, selecciona disco sin ambigüedad, backup opcional, instala Windows, drivers OEM, postinstalación con espera de red/reanudación y final honesto completo/incompleto. Fase 1 no reinicia ni apaga automáticamente.

Confianza: servidor firma entitlement y consumo; cliente verifica. Offline solo con gracia/token limitado; proveedor/usuario requiere control online o token corto de un uso para restricción fuerte.

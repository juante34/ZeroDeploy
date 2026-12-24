// Planes comerciales ZeroDeploy USB (v5.2, contrato unificado).
//
// ÚNICA fuente de verdad de planes/features/modos: los mismos tokens que
// usan Builder (Builder/Models/BuilderModels.cs ZeroDeployPlan), el perfil
// USB firmado y WinPE (DeployEngine/WinPE/ZeroDeploy-Licensing.ps1).
//   modos:    workshop | supplier | enduser
//   features: usb-workshop, usb-supplier, usb-enduser, winget-catalog,
//             white-label, domain, custom-apps, desktop-files,
//             backup-basic, backup-pro, oem-drivers, offline-preissue
//             (+ multi-client-profiles solo pro-msp, sin gating en Builder)
// Free = taller básico local (10 despliegues por USB/perfil firmado, sin
// entitlement USB); su cuota API solo aplica si se activa/reserva online.
// Pro comercial = entitlement Builder (scope=builder, ligado a
// deviceIdHash) + entitlement USB por pendrive (scope=usb, ligado a
// profileHash+usbIdHash+mode, exp 72 h). Precios/límites son hipótesis en
// validación (ver PLAN_COMERCIAL.md), no una oferta activa.
//
// - deploymentQuota: despliegues incluidos por mes natural (UTC). null =
//   sin cuota incluida: cada despliegue consume 1 crédito del tenant.
// - maxProfiles: perfiles distintos (por profileHash = SHA256 de los bytes
//   exactos de usb-profile.json) autorizables. null = ilimitado.
// - maxDevices: equipos Builder vinculados a la licencia (deviceIdHash).
// - maxInstallationsPerUsb: tope por USB (null = sin tope de plan; el
//   perfil firmado puede llevar uno menor). Free: 10 fijos.
// - maxPreissueBatch: tokens offline por petición (0 = sin offline-preissue).
// - offlineGrace: SOLO se materializa en el entitlement USB de modo
//   workshop (máx. 3 despliegues, ventana 72 h); nunca en supplier/enduser
//   ni en el entitlement Builder.

export const PLAN_NAMES = ["free", "pro-tech", "pro-msp"];
export const USB_MODES = ["workshop", "supplier", "enduser"];
export const MODE_FEATURE = {
  workshop: "usb-workshop",
  supplier: "usb-supplier",
  enduser: "usb-enduser",
};
export const ALL_FEATURES = [
  "usb-workshop", "usb-supplier", "usb-enduser", "winget-catalog",
  "white-label", "domain", "custom-apps", "desktop-files",
  "backup-basic", "backup-pro", "oem-drivers", "offline-preissue",
  "multi-client-profiles",
];
export const OFFLINE_GRACE = { maxDeployments: 3, windowHours: 72, modes: ["workshop"] };

const PRO_FEATURES = [
  "usb-workshop", "usb-supplier", "usb-enduser", "winget-catalog",
  "white-label", "domain", "custom-apps", "desktop-files",
  "backup-basic", "backup-pro", "oem-drivers", "offline-preissue",
];

export const PLANS = {
  free: {
    plan: "free",
    features: ["usb-workshop", "winget-catalog", "backup-basic"],
    modes: ["workshop"],
    limits: {
      maxProfiles: 1,
      maxDevices: 1,
      maxInstallationsPerUsb: 10,
      deploymentQuota: 3,
      maxPreissueBatch: 0,
      entitlementTtlHours: 72,
      deploymentTokenTtlMinutes: 15,
      preissueMaxTtlHours: 0,
      allowedUsbModes: ["workshop"],
      offlineGrace: null,
    },
  },
  "pro-tech": {
    plan: "pro-tech",
    features: [...PRO_FEATURES],
    modes: [...USB_MODES],
    limits: {
      maxProfiles: 5,
      maxDevices: 2,
      maxInstallationsPerUsb: 50,
      deploymentQuota: 25,
      maxPreissueBatch: 10,
      entitlementTtlHours: 72,
      deploymentTokenTtlMinutes: 15,
      preissueMaxTtlHours: 72,
      allowedUsbModes: [...USB_MODES],
      offlineGrace: null, // solo en el entitlement USB workshop
    },
  },
  "pro-msp": {
    plan: "pro-msp",
    features: [...PRO_FEATURES, "multi-client-profiles"],
    modes: [...USB_MODES],
    limits: {
      maxProfiles: null,
      maxDevices: 10,
      maxInstallationsPerUsb: null,
      deploymentQuota: null,
      maxPreissueBatch: 50,
      entitlementTtlHours: 72,
      deploymentTokenTtlMinutes: 15,
      preissueMaxTtlHours: 72,
      allowedUsbModes: [...USB_MODES],
      offlineGrace: null,
    },
  },
};

export function getPlan(planName) {
  return PLANS[planName] ?? null;
}

function cloneLimits(limits) {
  return {
    ...limits,
    allowedUsbModes: [...(limits.allowedUsbModes ?? [])],
    offlineGrace: limits.offlineGrace
      ? { ...limits.offlineGrace, modes: [...limits.offlineGrace.modes] }
      : null,
  };
}

/** Copia segura para meter en el JWT / respuestas (sin referencias mutables). */
export function planEntitlement(planName) {
  const def = getPlan(planName) ?? PLANS.free;
  return {
    plan: def.plan,
    features: [...def.features],
    modes: [...def.modes],
    limits: cloneLimits(def.limits),
  };
}

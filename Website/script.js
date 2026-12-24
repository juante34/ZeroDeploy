// ZeroDeploy — landing borrador local.
// Sin dependencias, sin analítica y sin envío de datos.
(function () {
  "use strict";

  // Navegación móvil accesible.
  var toggle = document.querySelector("[data-nav-toggle]");
  var nav = document.querySelector("[data-nav]");

  if (toggle && nav) {
    toggle.addEventListener("click", function () {
      var isOpen = nav.classList.toggle("is-open");
      toggle.setAttribute("aria-expanded", String(isOpen));
    });

    nav.addEventListener("click", function (event) {
      if (event.target.closest("a")) {
        nav.classList.remove("is-open");
        toggle.setAttribute("aria-expanded", "false");
      }
    });

    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && nav.classList.contains("is-open")) {
        nav.classList.remove("is-open");
        toggle.setAttribute("aria-expanded", "false");
        toggle.focus();
      }
    });
  }

  // Formulario de demostración: nunca envía ni guarda datos.
  var form = document.querySelector("[data-pilot-form]");
  var status = document.querySelector("[data-form-status]");

  if (form && status) {
    form.addEventListener("submit", function (event) {
      event.preventDefault();
      status.textContent =
        "Esto es una demostración: no se ha enviado ni guardado ningún dato. " +
        "El canal real de contacto se activará cuando se apruebe la publicación.";
    });
  }

  // Año del pie de página.
  var year = document.querySelector("[data-year]");
  if (year) {
    year.textContent = String(new Date().getFullYear());
  }
})();

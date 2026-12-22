/**
 * Pulling past the end of the page shows the canvas behind it. There is only one canvas,
 * so it takes the footer's colour while the footer is in view and the top's otherwise.
 */
const footer = document.querySelector("body > footer")

if (footer) {
  new IntersectionObserver(([entry]) => {
    document.documentElement.toggleAttribute("data-at-footer", entry.isIntersecting && scrollY > 0)
  }).observe(footer)
}

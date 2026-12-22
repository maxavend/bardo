/**
 * The strip above the floating navigation, and the browser's own bar, take the colour of
 * the section under them: the home page alternates yellow and ink.
 */
const edge = document.querySelector<HTMLElement>(".browser-theme-edge")
const theme = document.querySelector<HTMLMetaElement>('meta[name="theme-color"]')
const yellow = new Set<Element>()

const observer = new IntersectionObserver(
  entries => {
    for (const { target, isIntersecting } of entries) {
      if (isIntersecting) yellow.add(target)
      else yellow.delete(target)
    }
    const surface = yellow.size ? "yellow" : "ink"
    if (!edge || edge.dataset.surface === surface) return
    edge.dataset.surface = surface
    if (theme) theme.content = getComputedStyle(edge).getPropertyValue("--ground").trim()
  },
  // Only the first pixels of the viewport count.
  { rootMargin: "0px 0px -99% 0px" }
)
for (const section of document.querySelectorAll('main > [data-surface="yellow"]')) observer.observe(section)

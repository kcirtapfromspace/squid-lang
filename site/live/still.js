// What the page shows when a live part cannot run: everything that waits in its `noscript`.
export const still = place => {
  for (const n of place.querySelectorAll('noscript')) n.replaceWith(document.createRange().createContextualFragment(n.textContent))
}
export const less = matchMedia('(prefers-reduced-motion:reduce)')
// Calls `start` once, as soon as somebody is `far` from the place.
export const near = (place, far, start) => new IntersectionObserver((all, me) => {
  if (!all.some(x => x.isIntersecting)) return
  me.disconnect()
  start()
}, { rootMargin: far }).observe(place)

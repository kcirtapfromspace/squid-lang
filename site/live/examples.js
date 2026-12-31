// Starts the examples that need neither files nor a network. Each is the program that the page shows, with a few lines (site/code/live/)
// that take a text and give the answer. What a visitor reads is Squid's. If one does not start, its recorded run is there.
const KEYS = { ArrowUp: 'up', ArrowDown: 'down', ' ': ' ' }

const start = async demo => {
  const squid = await (await import(`./${demo.dataset.name}.js`)).default()
  const field = demo.querySelector('textarea, input'), out = demo.querySelector('.says')
  const gone = e => { demo.classList.add('gone'); console.warn(e) }
  const safe = f => e => { try { f(e) } catch (e) { gone(e) } }
  if (field) {
    const answer = safe(() => { if (squid.render) out.innerHTML = squid.render(field.value); else out.textContent = squid.answer(field.value) })
    field.oninput = answer
    answer()
  } else {
    let list = ''
    const press = key => { [list, out.textContent] = JSON.parse(squid.press(list, key)) }
    out.onkeydown = safe(e => {
      if (!KEYS[e.key] || e.ctrlKey || e.metaKey || e.altKey) return
      e.preventDefault()
      press(KEYS[e.key])
    })
    out.onclick = safe(e => {
      const { paddingTop, lineHeight } = getComputedStyle(out)
      press('@' + Math.floor((e.clientY - out.getBoundingClientRect().top - parseFloat(paddingTop)) / parseFloat(lineHeight)))
    })
    safe(press)('')
  }
  demo.classList.add('alive')
}

// Only what is about to be seen is fetched.
const near = new IntersectionObserver(all => {
  for (const { isIntersecting, target } of all) if (isIntersecting) {
    near.unobserve(target)
    start(target).catch(e => { target.classList.add('gone'); console.warn(e) })
  }
}, { rootMargin: '600px' })
for (const demo of document.querySelectorAll('.demo')) near.observe(demo)

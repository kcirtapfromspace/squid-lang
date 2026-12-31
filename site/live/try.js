// Carries the text of "Try Squid" to the compiler and its answer to the page. The compiler is a Squid program (site/src/editor.sq, which
// uses self/). It works in a thread of its own, so that nothing a visitor writes can stop the page. Until it is there, and if anything
// fails, the form goes to the server.
const form = document.querySelector('form'), area = form.elements.code, result = document.querySelector('.result'), said = form.querySelector('.aloud')
const paper = area.parentNode, [under, over] = paper.querySelectorAll('pre')
const PATIENCE = 5000

const start = async () => {
  const squid = await (await import('./colours.js')).default()
  let worker = null, limit = 0, timer = 0, composing = false, gone = false
  // What the compiler is looking at, what it should do next and with which text, and the text that the page shows its answer for.
  let busy = null, next = null, wanted = null, shown = null, hired = null

  const giveUp = e => {
    gone = true
    clearTimeout(timer)
    clearTimeout(limit)
    worker?.terminate()
    document.body.classList.remove('alive')
    console.warn(e)
  }
  const hire = () => {
    worker = new Worker(new URL('./compiler.js', import.meta.url), { type: 'module' })
    worker.onmessage = heard
    worker.onerror = e => giveUp(e.message)
    busy = ''
    // The first one may take its time, as the server checks until it is there. One that takes over may not.
    if (hired !== null) limit = setTimeout(giveUp, 2 * PATIENCE, 'no other compiler came')
    hired = false
  }
  const ask = kind => {
    clearTimeout(timer)
    if (busy !== null) {
      if (kind === 'fix') wanted = area.value
      if (next !== 'fix') next = kind
      return
    }
    if (kind === 'check' && area.value === shown) return
    busy = area.value
    limit = setTimeout(stopped, PATIENCE, true)
    worker.postMessage([kind, busy])
  }
  const goOn = () => {
    // Whoever asked for a repair and then wrote on did not ask for it in the new text.
    const kind = next === 'fix' && wanted !== area.value ? 'check' : next
    busy = next = null
    if (kind) ask(kind)
  }
  const show = ([page, marks, aloud], text) => {
    shown = text
    result.innerHTML = page
    // A last line without anything in it has no height of its own.
    under.innerHTML = marks + '\n'
    said.textContent = aloud
    scrolled()
  }
  // It took too long, or it broke: another one takes over, and this text is not tried again.
  const stopped = late => {
    clearTimeout(limit)
    worker.terminate()
    show(JSON.parse(squid.stopped(late)), busy)
    if (busy !== area.value) next = 'check'
    hire()
  }
  const heard = ({ data: [kind, answer] }) => {
    if (gone) return
    clearTimeout(limit)
    if (kind === 'ready') return alive()
    if (kind === 'failed') return hired ? stopped(false) : giveUp(answer)
    if (busy === area.value) {
      if (kind === 'check') show(JSON.parse(answer), busy)
      else if (answer !== busy) replace(answer)
      else next ??= 'check'
    } else next ??= 'check'
    goOn()
  }
  const alive = () => {
    hired = true
    // Not in the middle of a letter that is being put together.
    if (composing) return area.addEventListener('compositionend', () => setTimeout(alive), { once: true })
    if (!document.body.classList.contains('alive')) {
      colour()
      document.body.classList.add('alive')
      fit()
    }
    next ??= 'check'
    goOn()
  }
  const replace = text => {
    area.focus()
    area.select()
    // This way the change can be undone with the keyboard. Not every browser knows it.
    if (!document.execCommand('insertText', false, text)) { area.value = text; written() }
    area.setSelectionRange(0, 0)
    area.scrollTo(0, 0)
  }

  // Under and over the text lie layers that have to stand where the text stands, beside its scrollbars.
  const scrolled = () => { for (const p of [under, over]) p.scrollTo(area.scrollLeft, area.scrollTop) }
  const fit = () => { for (const p of [under, over]) { p.style.width = area.clientWidth + 'px'; p.style.height = area.clientHeight + 'px' } scrolled() }
  const colour = () => { over.innerHTML = squid.colours(area.value) + '\n'; scrolled() }
  const written = () => {
    if (gone) return
    try { colour() } catch (e) { return giveUp(e) }
    // The marks belong to the text before.
    under.textContent = ''
    shown = null
    fit()
    clearTimeout(timer)
    timer = setTimeout(() => ask('check'), 60)
  }

  area.addEventListener('compositionstart', () => { composing = true })
  area.addEventListener('compositionend', () => { composing = false })
  area.addEventListener('input', () => { if (document.body.classList.contains('alive')) written() })
  area.addEventListener('scroll', scrolled)
  new ResizeObserver(fit).observe(area)
  form.addEventListener('submit', e => {
    if (!document.body.classList.contains('alive')) return
    e.preventDefault()
    ask(e.submitter?.value === 'fix' ? 'fix' : 'check')
  })
  hire()
}

// The compiler is 800 kB on the way, so it only comes for those who have come this far.
new IntersectionObserver((all, me) => {
  if (!all.some(x => x.isIntersecting)) return
  me.disconnect()
  start().catch(e => console.warn(e))
}).observe(area)

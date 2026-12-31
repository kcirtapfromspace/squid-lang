// Carries the text of "Try Squid" to the compiler and its answer to the page. The compiler is a Squid program (site/src/editor.sq,
// which uses self/), and `editor.js`, which loads it, is written by squidc. Whatever fails, the form still goes to the server.
const form = document.querySelector('form'), area = form.elements.code, result = document.querySelector('.result')

const start = async () => {
  const squid = await (await import('./editor.js')).default()
  const paper = document.createElement('div'), under = document.createElement('pre'), over = document.createElement('pre'), said = document.createElement('p')
  paper.className = 'paper'
  said.className = 'aloud'
  said.setAttribute('role', 'status')
  under.ariaHidden = over.ariaHidden = 'true'
  let last = 0, timer = 0, before = null

  const giveUp = e => {
    clearTimeout(timer)
    document.body.classList.remove('alive')
    paper.replaceWith(area)
    for (const [name, f] of [['input', written], ['scroll', scrolled]]) area.removeEventListener(name, f)
    form.removeEventListener('submit', sent)
    console.warn(e)
  }
  const scrolled = () => { for (const p of [under, over]) p.scrollTo(area.scrollLeft, area.scrollTop) }
  const look = () => {
    clearTimeout(timer)
    if (area.value === before) return
    before = area.value
    const from = performance.now(), [shown, marks, aloud] = squid.check(before).split('\0')
    last = performance.now() - from
    result.innerHTML = shown
    // A last line without anything in it has no height of its own.
    under.innerHTML = marks + '\n'
    said.textContent = aloud
    scrolled()
  }
  const guarded = f => () => { try { f() } catch (e) { giveUp(e) } }
  const colour = () => { over.innerHTML = squid.colours(area.value) + '\n'; scrolled() }
  const written = guarded(() => {
    colour()
    // The marks belong to the text before. A slow machine waits until the hand rests.
    under.textContent = ''
    clearTimeout(timer)
    timer = setTimeout(guarded(look), Math.min(600, 40 + 4 * last))
  })
  const sent = e => {
    e.preventDefault()
    guarded(() => {
      if (e.submitter?.value === 'fix') {
        const better = squid.fix(area.value)
        if (better !== area.value) {
          area.focus()
          area.select()
          // This way the change can be undone with the keyboard. Not every browser knows it.
          if (!document.execCommand('insertText', false, better)) area.value = better
          area.setSelectionRange(0, 0)
          area.scrollTo(0, 0)
        }
      }
      colour()
      look()
    })()
  }

  colour()
  area.before(paper)
  paper.append(under, over, area)
  form.append(said)
  look()
  document.body.classList.add('alive')
  area.addEventListener('input', written)
  area.addEventListener('scroll', scrolled)
  form.addEventListener('submit', sent)
}

// The compiler is 800 kB on the way, so it only comes for those who have come this far.
new IntersectionObserver((all, me) => {
  if (!all.some(x => x.isIntersecting)) return
  me.disconnect()
  start().catch(e => console.warn(e))
}).observe(area)

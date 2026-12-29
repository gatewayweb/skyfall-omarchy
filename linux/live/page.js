// What every test page does: it tells the test what a person would see changed.
// The test never asks Skyfall whether it worked.
const page = location.pathname.slice(1), S = {page, clicks: [], y: 0}
const tell = () => fetch('/state', {method: 'POST', body: JSON.stringify(S)})
function show(name, pages) {
  document.querySelector('nav').innerHTML = Object.keys(pages).filter(p => !pages[p].startsWith('<!---->'))
    .map(p => `<a href="/${p}">${p[0].toUpperCase() + p.slice(1)}</a>`).join('')
  document.querySelector('main').innerHTML = pages[page]
  document.title = page[0].toUpperCase() + page.slice(1) + ' - ' + name
  document.querySelectorAll('[data-k]').forEach(e => e.addEventListener('input', () => {
    S[e.dataset.k] = e.type == 'checkbox' ? e.checked : e.value
    if (e.dataset.k == 'dark') document.body.classList.toggle('dark', e.checked)
    tell() }))
  document.querySelectorAll('[data-c]').forEach(e => e.addEventListener('click', () => { S.clicks.push(e.dataset.c); tell() }))
  document.querySelector('[data-k=search]')?.addEventListener('keydown', e => { if (e.key == 'Enter') { S.clicks.push('search'); tell() } })
  let t; addEventListener('scroll', () => { clearTimeout(t); t = setTimeout(() => {
    S.y = Math.round(scrollY); S.end = scrollY + innerHeight > document.body.scrollHeight - 40; tell() }, 60) })
}
// Things in a picture have no name: they can only be seen. Spots are [name, x, y, radius].
function watch(canvas, spots, text) {
  canvas.onclick = e => { const [x, y] = [e.offsetX, e.offsetY], h = spots.find(s => Math.hypot(x - s[1], y - s[2]) < (s[3] || 45))
    S.clicks.push(h ? h[0] : x > text[1] && x < text[2] && y > text[3] && y < text[4] ? text[0] : 'nothing'); tell() }
}
addEventListener('load', () => { tell(); setInterval(async () => { const to = await (await fetch('/go')).text(); if (to) location.href = to }, 200) })

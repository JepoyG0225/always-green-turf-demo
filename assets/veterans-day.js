(() => {
  const ends = Date.parse('2026-11-16T00:00:00-07:00');
  const key = 'agt-veterans-weekend-2026';
  if (Date.now() >= ends) return;
  try { if (sessionStorage.getItem(key)) return; } catch {}
  setTimeout(() => {
    if (Date.now() >= ends || document.activeElement?.matches('input, textarea, select') || document.querySelector('dialog[open]')) return;
    const dialog = document.createElement('dialog');
    if (!dialog.showModal) return;
    dialog.className = 'agt-veterans';
    dialog.setAttribute('aria-label', 'Veterans Day weekend special');
    dialog.innerHTML = `
      <a class="vet-book" href="/direct-booking#schedule"><img src="/assets/veterans-weekend.jpg" width="1080" height="1350" alt="Check if you qualify for an instant rebate up to $3,500 on a full yard transformation for qualifying Phoenix-metro homeowners. Veterans and active military receive an additional 5% off, up to $500."></a>
      <a class="vet-phone" href="tel:4805305476" aria-label="Call 480-530-5476"></a>
      <button class="vet-close" aria-label="Close Veterans Day offer" autofocus>×</button>`;
    document.body.append(dialog);
    dialog.querySelector('button').onclick = () => dialog.close();
    dialog.onclick = event => { if (event.target === dialog) dialog.close(); };
    dialog.addEventListener('close', () => dialog.remove(), {once:true});
    dialog.showModal();
    try { sessionStorage.setItem(key, 'shown'); } catch {}
  }, 1800);
})();

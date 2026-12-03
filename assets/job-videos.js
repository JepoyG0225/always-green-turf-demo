// Session URLs stay in memory only. Google credentials never reach the browser.
(() => {
  const input = document.getElementById('completedVideos');
  const status = document.getElementById('videoStatus');
  const list = document.getElementById('videoList');
  const cache = new Map();
  let widget, botToken = '', enabled = false;
  input.addEventListener('change', () => {
    list.textContent = Array.from(input.files).map(f => `${f.name} (${(f.size / 1048576).toFixed(1)} MB)`).join('\n');
  });
  async function setup() {
    const r = await fetch('/api/job-video-upload');
    if (!r.ok) throw new Error('Video configuration unavailable.');
    const config = await r.json();
    if (!config.enabled) { status.textContent = 'Video uploads are awaiting activation. Photo reports are still available.'; return; }
    await new Promise((resolve, reject) => {
      const script = document.createElement('script');
      script.src = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
      script.onload = resolve; script.onerror = reject; document.head.appendChild(script);
    });
    widget = window.turnstile.render('#videoSecurity', {
      sitekey: config.siteKey, action: 'job-video', appearance: 'interaction-only',
      callback: token => { botToken = token; },
      'expired-callback': () => { botToken = ''; },
      'error-callback': () => { botToken = ''; status.textContent = 'Upload security check unavailable. Refresh to retry, or submit photos only.'; },
    });
    enabled = true; input.disabled = false;
    status.textContent = 'Optional: up to 5 videos, 250 MB each. Saved by job and completion date in AGTAZ Raw videos.';
  }
  setup().catch(() => { status.textContent = 'Video uploads are unavailable. Refresh to retry; photo reports are still available.'; });
  const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
  async function send(file, session, index, count) {
    let offset = 0, failures = 0;
    // Also recover an upload whose final response was lost on a previous submit.
    const probe = await fetch(session.url, { method: 'PUT', headers: { 'Content-Range': `bytes */${file.size}` }, signal: AbortSignal.timeout(30000) });
    if (probe.ok) {
      const done = await probe.json();
      if (done.id) return { id: done.id, receipt: session.receipt };
    }
    if (probe.status !== 308) throw new Error('Video session expired or unavailable. Reselect the videos and try again.');
    const received = probe.headers.get('Range');
    offset = received ? Number(received.match(/bytes=0-(\d+)/)?.[1]) + 1 : 0;
    if (!Number.isSafeInteger(offset) || offset < 0 || offset >= file.size) throw new Error('Cannot confirm uploaded video. Reselect it and retry.');
    while (offset < file.size) {
      status.textContent = `Uploading video ${index + 1} of ${count}: ${Math.floor(offset / file.size * 100)}%. Keep this page open.`;
      let r;
      try {
        const end = Math.min(offset + 8 * 1024 * 1024, file.size);
        r = await fetch(session.url, { method: 'PUT', headers: { 'Content-Type': file.type, 'Content-Range': `bytes ${offset}-${end - 1}/${file.size}` }, body: file.slice(offset, end), signal: AbortSignal.timeout(120000) });
        if (r.status >= 500) throw new Error('Temporary upload failure');
      } catch (e) {
        if (++failures > 3) throw new Error('Video connection interrupted. Click Submit Report to retry without re-uploading completed videos.');
        await pause(failures * 1000);
        // Ask Drive how much it actually received before resuming.
        r = await fetch(session.url, { method: 'PUT', headers: { 'Content-Range': `bytes */${file.size}` }, signal: AbortSignal.timeout(30000) });
      }
      if (r.ok) {
        const result = await r.json();
        if (!result.id) throw new Error('Google did not confirm the video upload.');
        return { id: result.id, receipt: session.receipt };
      }
      if (r.status !== 308) throw new Error('Video upload failed. Please retry; if the session expired, reselect the video.');
      const range = r.headers.get('Range');
      const next = range ? Number(range.match(/bytes=0-(\d+)/)?.[1]) + 1 : 0;
      if (!Number.isSafeInteger(next) || next < offset || next >= file.size || (next === offset && ++failures > 3)) throw new Error('Cannot resume video upload. Please reselect the video and retry.');
      offset = next;
    }
    throw new Error('Video upload was not confirmed. Please retry.');
  }
  window.jobVideoUpload = async (job, date) => {
    const files = Array.from(input.files);
    if (!files.length) return [];
    if (!enabled) throw new Error('Video uploads are unavailable.');
    const types = { 'video/mp4': /\.mp4$/i, 'video/quicktime': /\.mov$/i, 'video/webm': /\.webm$/i };
    if (files.length > 5 || files.some(f => !types[f.type]?.test(f.name) || f.size <= 0 || f.size > 250 * 1048576)) throw new Error('Choose up to 5 MP4, MOV or WebM videos, no more than 250 MB each.');
    const key = `${job}\n${date}`;
    const pending = files.filter(f => cache.get(f)?.key !== key);
    if (pending.length) {
      if (!botToken) throw new Error('Please wait for the upload security check, then submit again.');
      const r = await fetch('/api/job-video-upload', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ job_name: job, install_completion_date: date, botToken, files: pending.map(f => ({ name: f.name, size: f.size, type: f.type })) }) });
      botToken = ''; window.turnstile.reset(widget);
      const data = await r.json();
      if (!r.ok) throw new Error(data.error || 'Unable to start video uploads.');
      pending.forEach((f, i) => cache.set(f, { key, session: data.sessions[i] }));
    }
    const result = [];
    for (let i = 0; i < files.length; i++) {
      const record = cache.get(files[i]);
      if (!record.result) record.result = await send(files[i], record.session, i, files.length);
      result.push(record.result);
    }
    status.textContent = 'Videos uploaded to Google Drive. Sending your report…';
    return result;
  };
})();

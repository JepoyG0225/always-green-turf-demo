// Use the public widget ID from AGTAZ → Sites → Chat Widget → Get Code.
// The widget's Live Chat contact form must require name, email and phone.
function loadAgtChat() {
  const widgetId = '6aeb48758ce56cf5b3bc38b4';
  if (!widgetId || document.querySelector(`script[data-widget-id="${widgetId}"]`)) return;

  const loader = document.createElement('script');
  loader.src = 'https://widgets.leadconnectorhq.com/loader.js';
  loader.dataset.resourcesUrl = 'https://widgets.leadconnectorhq.com/chat-widget/loader.js';
  loader.dataset.widgetId = widgetId;
  loader.async = true;
  // HighLevel also loads a legacy widget inside a hidden tag-manager container.
  // Apply the position to the instance created by this loader alone.
  const observer = new MutationObserver(() => {
    const instance = loader.getAttribute('data-loader-instance');
    if (!instance) return;
    const widget = document.querySelector(`chat-widget[data-loader-instance-id="${CSS.escape(instance)}"]`);
    if (!widget) return;
    widget.position = 'bottom-right';
    // Keep the floating consultation link across the page from the chat.
    const consultation = document.getElementById('fcta');
    if (consultation) {
      consultation.style.left = '26px';
      consultation.style.right = 'auto';
    }
    observer.disconnect();
  });
  observer.observe(document.body, {childList:true, subtree:true});
  loader.addEventListener('error', () => observer.disconnect(), {once:true});
  document.body.append(loader);
}

(() => {
  const opensAt = Date.parse('2026-11-05T02:32:26+08:00');
  const remaining = opensAt - Date.now();
  if (remaining > 0) {
    window.setTimeout(loadAgtChat, remaining);
  } else {
    loadAgtChat();
  }
})();

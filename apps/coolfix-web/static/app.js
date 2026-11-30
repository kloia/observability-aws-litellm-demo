(function () {
  const chat = document.getElementById('chat');
  const log = document.getElementById('log');
  const form = document.getElementById('form');
  const input = document.getElementById('input');
  const send = document.getElementById('send');
  const quick = document.getElementById('quick');
  const { tracer, trace, context } = window.coolfix || {};

  // One short span per tracked button, named by its data-track, so click paths read clearly in traces.
  document.addEventListener('click', function (e) {
    const el = e.target.closest('[data-track]');
    if (!el || !tracer) return;
    tracer.startSpan('ui.' + el.dataset.track, { attributes: { 'ui.element': el.dataset.track } }).end();
  }, true);

  function newSession() {
    const id = (crypto.randomUUID && crypto.randomUUID()) || String(Date.now()) + Math.random();
    try { sessionStorage.setItem('coolfix-session', id); } catch (e) {}
    return id;
  }
  let session = (function () {
    try { return sessionStorage.getItem('coolfix-session'); } catch (e) { return null; }
  })() || newSession();

  function add(text, cls) {
    const el = document.createElement('div');
    el.className = cls === 'ticket' ? 'ticket' : 'msg ' + cls;
    if (cls === 'ticket') {
      const b = document.createElement('b');
      b.textContent = 'Your repair ticket has been created';
      el.appendChild(b);
      el.appendChild(document.createTextNode(text));
    } else {
      el.textContent = text;
    }
    log.appendChild(el);
    log.scrollTop = log.scrollHeight;
    return el;
  }

  function typing() {
    const el = document.createElement('div');
    el.className = 'msg bot';
    el.innerHTML = '<span class="typing"><i></i><i></i><i></i></span>';
    log.appendChild(el);
    log.scrollTop = log.scrollHeight;
    return el;
  }

  function openChat() {
    chat.hidden = false;
    document.body.classList.add('chat-open');
    input.focus();
  }
  function closeChat() {
    chat.hidden = true;
    document.body.classList.remove('chat-open');
  }
  function reset() {
    session = newSession();
    log.textContent = '';
    quick.hidden = false;
    add('Hello, I am the CoolFix assistant. What brand and model is your air conditioner, and what is wrong with it?', 'bot');
  }

  async function post(text) {
    const res = await fetch('/api/chat', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ session_id: session, message: text }),
    });
    if (!res.ok) throw new Error('HTTP ' + res.status);
    return res.json();
  }

  async function submit(text) {
    text = text.trim();
    if (!text || send.disabled) return;
    openChat();
    quick.hidden = true;
    add(text, 'me');
    input.value = '';
    send.disabled = true;
    const pending = typing();

    // Message text is never put on the span, only its length.
    const span = tracer ? tracer.startSpan('chat.send', { attributes: { 'chat.message_length': text.length } }) : null;
    try {
      const data = span
        ? await context.with(trace.setSpan(context.active(), span), () => post(text))
        : await post(text);
      pending.textContent = data.reply;
      if (data.ticket_id) add('Your ticket number is ' + data.ticket_id + '. A technician in your area will be assigned.', 'ticket');
      if (span) span.setAttribute('chat.ticket_created', Boolean(data.ticket_id));
    } catch (err) {
      pending.textContent = 'I cannot answer right now, please try again in a moment.';
      if (span) span.recordException(err);
    } finally {
      if (span) span.end();
      send.disabled = false;
      input.focus();
    }
  }

  document.querySelectorAll('[data-open-chat]').forEach(function (b) { b.addEventListener('click', openChat); });
  document.querySelectorAll('[data-ask]').forEach(function (b) {
    b.addEventListener('click', function () { submit(b.dataset.ask); });
  });
  document.querySelectorAll('.qchip').forEach(function (b) {
    b.addEventListener('click', function () { submit(b.dataset.text); });
  });
  document.getElementById('chat-close').addEventListener('click', closeChat);
  document.getElementById('chat-reset').addEventListener('click', reset);
  form.addEventListener('submit', function (e) { e.preventDefault(); submit(input.value); });
  reset();
})();

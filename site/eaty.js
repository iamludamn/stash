'use strict';

const one = (selector) => document.querySelector(selector);
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const hero = one('#feed');

let biteTimer;
hero.addEventListener('click', () => {
  if (hero.classList.contains('feeding')) return;
  hero.classList.add('feeding');
  clearTimeout(biteTimer);
  biteTimer = setTimeout(() => hero.classList.remove('feeding'), reduced.matches ? 250 : 1010);
});

document.addEventListener('pointermove', (event) => {
  if (reduced.matches || event.pointerType !== 'mouse' || scrollY > innerHeight) return;
  const { x, y, width, height } = hero.getBoundingClientRect();
  const angle = Math.atan2(event.clientY - y - height * .44, event.clientX - x - width / 2);
  const eyes = one('.eyes');
  eyes.style.setProperty('--look-x', Math.cos(angle) * 32 + 'px');
  eyes.style.setProperty('--look-y', Math.sin(angle) * 24 + 'px');
}, { passive: true });

const film = one('#film video');
document.querySelectorAll('[data-open]').forEach(link => {
  link.addEventListener('click', () => {
    const dialog = document.getElementById(link.dataset.open);
    dialog.showModal();
    if (dialog.id === 'film') film.play().catch(() => film.focus());
  });
});
document.querySelectorAll('dialog').forEach(dialog => {
  dialog.querySelector('.close').addEventListener('click', () => dialog.close());
  dialog.addEventListener('click', event => {
    if (event.target !== dialog) return;
    const rect = dialog.getBoundingClientRect();
    if (event.clientX < rect.left || event.clientX > rect.right ||
        event.clientY < rect.top || event.clientY > rect.bottom) dialog.close();
  });
});
one('#film').addEventListener('close', () => film.pause());

const copy = one('#copy');
let copyTimer;
copy.addEventListener('click', async () => {
  const code = one('#install code');
  try {
    await navigator.clipboard.writeText(code.textContent);
    copy.textContent = 'Copied';
  } catch {
    // Local files and embedded previews can have clipboard access disabled.
    const range = document.createRange();
    range.selectNodeContents(code);
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
    copy.textContent = 'Text selected';
  }
  clearTimeout(copyTimer);
  copyTimer = setTimeout(() => { copy.textContent = 'Copy'; }, 2300);
});

// A sandboxed illustration. Only the two editable examples live in memory.
const examples = {
  draft: {
    text: 'Add a shortcut to archive mail.',
    prompt: 'An idea mid-chat? Edit the draft, then tap the keys below to save it.'
  },
  selection: {
    text: 'Keep starred emails at the top.',
    prompt: 'Want to save just one line? Tap the keys below to grab the highlighted text.'
  },
  screenshot: {
    text: 'Fix the clipped Send button on mobile.',
    prompt: 'With no text to capture, both Shift keys take a screenshot. Add a prompt and save it.'
  }
};

const demo = one('#demo');
const stage = one('#stage');
const surface = one('#window');
const instruction = one('#instruction');
const controls = one('#controls');
const peek = one('#peek');
const choices = demo.querySelectorAll('[data-example]');
const shifts = new Set();
let example = 'draft';
let step = 'capture';
let saveTimer;

const picture = document.createElement('img');
picture.src = 'assets/compose.png';
picture.alt = 'A clipped Send button marked on a mobile compose screen';
const logo = '<svg aria-hidden="true"><use href="#mark"/></svg>';
const reset = '<button data-act="reset" class="text-link">Try again</button>';
const plus = '<span aria-hidden="true">+</span>';
const agent = '<svg aria-hidden="true" viewBox="0 0 56 50"><g fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round"><rect x="4" y="11" width="48" height="35" rx="11"/><path d="M28 4V11M1 23V33M55 23V33"/></g><rect x="11" y="18" width="34" height="20" rx="8"/><path d="M21 25v6M35 25v6" stroke="white" stroke-linecap="round" stroke-width="3"/></svg>';

function mock(title, body) {
  return '<div class="mock"><div class="mock-bar"><i class="dots" aria-hidden="true"></i><b>' +
    title + '</b><span class="ellipsis" aria-hidden="true">•••</span></div>' + body + '</div>';
}

function source() {
  switch (example) {
    case 'draft':
      return mock('ChatGPT', '<div class="mock-main"><div class="question">How can I speed up inbox triage?</div>' +
        '<p>Start with the most frequent action.<br>Which one do you repeat all day?</p>' +
        '<div class="typing">' + plus + '<input aria-label="Draft for the demo" maxlength="90" autocomplete="off" placeholder="Type an idea"></div></div>');
    case 'selection':
      return mock('X &nbsp; / &nbsp; Post', '<div class="mock-main"><div class="author">' +
        '<svg aria-hidden="true" viewBox="0 0 66 66"><circle cx="33" cy="33" r="31.5" fill="white" stroke="black" stroke-width="3"/>' +
        '<path d="M15 58Q34 37 51 58Q33 70 15 58M15 28C5 22 10 16 16 15Q17 6 25 10Q30 4 38 10C50 4 51 16 51 16C64 19 52 27 49 26Q34 24 32 17Q29 26 15 28"/>' +
        '<path d="M14 25Q16 49 32 49Q49 47 51 25M20 33h5M40 33h5M30 41q3 2 6 0" fill="none" stroke="black" stroke-width="2.6" stroke-linecap="round"/></svg>' +
        '<div><b>Eli Reed</b><span>@elisketch</span></div></div>' +
        '<p class="quote">A tiny detail I wish every inbox had.<br><mark></mark></p></div>');
    case 'screenshot':
      return mock('Eaty &nbsp; / &nbsp; Screenshot', '<div class="capture-body">' +
        '<div class="typing caption"><label for="caption">Prompt</label><input id="caption" autocomplete="off" maxlength="90" placeholder="Add a prompt"></div></div>');
  }
}

function panel(keep) {
  return '<div class="mock eaty-panel"><div class="tab-row">' + logo +
    '<button data-act="later" aria-pressed="' + !keep + '">Later</button>' +
    '<button data-act="keep" aria-pressed="' + keep + '">Keep</button></div>' +
    (keep ? '<div class="card reference">Use sentence case for button labels.</div>' :
      '<div class="card"><span class="tick">✓</span><div class="payload"></div></div>') +
    '<div class="panel-hint">' + (keep ? 'Saved for reference' : '↩ &nbsp; Paste to T3 Code <span>⌘K</span>') +
    '</div><div class="scratchpad">' + (keep ? '＋ &nbsp; Add something to keep' : '＋ &nbsp; Add a note or a prompt') + '</div></div>';
}

function fillPayload(container) {
  container.textContent = examples[example].text;
  if (example === 'screenshot') {
    container.prepend(picture.cloneNode());
  }
}

function render(next) {
  const animate = surface.childElementCount > 0 && !reduced.matches;
  clearTimeout(saveTimer);
  hidePeek();
  shifts.clear();
  stage.classList.remove('saving');
  step = next;
  choices.forEach(button => button.setAttribute('aria-pressed', button.dataset.example === example));
  switch (step) {
    case 'capture': {
      instruction.textContent = examples[example].prompt;
      controls.innerHTML = example === 'screenshot'
        ? '<button class="key-action" data-act="capture"><kbd>⌘ Enter</kbd> Save screenshot</button>'
        : '<button class="key-action" data-act="capture"><kbd>Left Shift</kbd> + <kbd>Right Shift</kbd> Capture</button>';
      surface.innerHTML = source();
      if (example === 'screenshot') {
        const image = picture.cloneNode();
        image.className = 'attachment';
        surface.querySelector('.capture-body').prepend(image);
      }
      const input = surface.querySelector('input');
      if (input) {
        input.value = examples[example].text;
        input.addEventListener('input', () => { examples[example].text = input.value; });
      } else {
        surface.querySelector('mark').textContent = examples[example].text;
      }
      break;
    }
    case 'later':
      instruction.textContent = 'Double-tap Right Shift on your Mac to open Later. Here, hold Space to preview or press Enter to paste.';
      controls.innerHTML = '<button data-act="peek">Hold <kbd>Space</kbd></button><button data-act="paste"><kbd>Enter</kbd> Paste</button>';
      surface.innerHTML = panel(false);
      fillPayload(surface.querySelector('.payload'));
      break;
    case 'keep':
      instruction.textContent = 'Keep is for text you’ll want to read again. Your recent capture is waiting in Later.';
      controls.innerHTML = '<button data-act="later"><kbd>⌘1</kbd> Back to Later</button>';
      surface.innerHTML = panel(true);
      break;
    case 'paste':
      instruction.textContent = 'Now it’s in the T3 input. Eaty removed it from Later after pasting. Press Enter again to send.';
      surface.innerHTML = mock('T3 Code &nbsp; / &nbsp; Mail', '<div class="mock-main"><div class="agent-title">New thread</div>' +
        '<div class="agent-inbox"><span class="payload"></span><span class="caret"></span></div></div>');
      fillPayload(surface.querySelector('.payload'));
      controls.innerHTML = '<button data-act="send"><kbd>Enter</kbd> Send</button>' + reset;
      break;
    case 'send':
      instruction.textContent = 'The agent has your prompt. Try another example, or use Eaty in your favorite Mac app.';
      surface.innerHTML = mock('T3 Code &nbsp; / &nbsp; Mail', '<div class="mock-main"><div class="sent payload"></div>' +
        '<div class="agent-working">' + agent + '<strong>Working…</strong></div></div>');
      fillPayload(surface.querySelector('.payload'));
      controls.innerHTML = reset;
      break;
  }
  if (animate) {
    surface.animate([
      { opacity: .1, transform: 'translateY(9px) scale(.98)' },
      { opacity: 1, transform: 'none' }
    ], { duration: 300, easing: 'ease-out' });
  }
}

function act(action) {
  if (action === 'peek' || action === step && action !== 'capture') return;
  if (action === 'capture') {
    const input = surface.querySelector('input');
    if (input && example === 'draft' && !input.value.trim()) {
      instruction.textContent = 'Type a draft to save, or choose Screenshot to try capturing an image.';
      input.focus();
      return;
    }
    if (input) input.disabled = true;
    // Both Shift keys also work while a source button has keyboard focus.
    if (document.activeElement.matches('[data-example]')) document.activeElement.blur();
    step = 'saving';
    stage.classList.add('saving');
    saveTimer = setTimeout(() => render('later'), reduced.matches ? 0 : 570);
  } else {
    render(action === 'reset' ? 'capture' : action);
  }
}
choices.forEach(button => button.addEventListener('click', () => {
  example = button.dataset.example;
  render('capture');
}));
demo.addEventListener('click', event => {
  const button = event.target.closest('[data-act]');
  if (button && step !== 'saving') act(button.dataset.act);
});

function showPeek() {
  if (step !== 'later' || !peek.hidden) return;
  fillPayload(peek);
  peek.hidden = false;
  one('[data-act="peek"]').classList.add('down');
}
function hidePeek() {
  peek.hidden = true;
  demo.querySelector('[data-act="peek"]')?.classList.remove('down');
}
demo.addEventListener('pointerdown', event => {
  const button = event.target.closest('[data-act="peek"]');
  if (button) {
    button.setPointerCapture(event.pointerId);
    showPeek();
  }
});
for (const type of ['pointerup', 'pointercancel', 'lostpointercapture']) {
  demo.addEventListener(type, hidePeek);
}
window.addEventListener('blur', () => { hidePeek(); shifts.clear(); });
demo.addEventListener('contextmenu', event => {
  if (event.target.closest('[data-act="peek"]')) event.preventDefault();
});

// Leave browser shortcuts alone unless the demo is in view and engaged.
function demoActive() {
  if (document.querySelector('dialog[open]')) return false;
  const rect = controls.getBoundingClientRect();
  return rect.top > 0 && rect.bottom < innerHeight &&
    (demo.contains(document.activeElement) || document.activeElement === document.body);
}
document.addEventListener('keydown', event => {
  if (event.isComposing || !demoActive()) return;
  const plain = !event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey;
  const isPreviewButton = event.target.matches('[data-act="peek"]');
  const shortcutTarget = event.target === document.body || isPreviewButton;
  if (event.repeat) {
    if (!peek.hidden || (event.key === 'Enter' && shortcutTarget)) event.preventDefault();
    return;
  }
  if (event.key === 'Shift' && step === 'capture' && example !== 'screenshot') {
    shifts.add(event.code);
    if (shifts.has('ShiftLeft') && shifts.has('ShiftRight')) act('capture');
  } else if (step === 'capture' && example === 'screenshot' && event.metaKey && event.key === 'Enter') {
    event.preventDefault();
    act('capture');
  } else if (step === 'later' && plain && event.code === 'Space' && shortcutTarget) {
    event.preventDefault();
    showPeek();
  } else if (step === 'later' && event.key === 'Escape') {
    hidePeek();
  } else if (plain && event.key === 'Enter' && (step === 'later' || step === 'paste') && peek.hidden &&
             shortcutTarget) {
    event.preventDefault();
    act(step === 'later' ? 'paste' : 'send');
  }
});
document.addEventListener('keyup', event => {
  if (event.key === 'Shift') shifts.delete(event.code);
  if (event.code === 'Space') hidePeek();
});

render('capture');

(() => {
  'use strict';

  const $ = (s) => document.querySelector(s);
  const $$ = (s) => [...document.querySelectorAll(s)];
  const root = document.documentElement;
  const language = $('#language');
  const localised = $$('[data-en], [data-label], [data-alt]').map(element => ({
    element,
    attribute: element.hasAttribute('data-label') ? 'aria-label' : element.hasAttribute('data-alt') ? 'alt' : '',
    zh: element.getAttribute('aria-label') ?? element.getAttribute('alt') ?? element.textContent,
    en: element.dataset.en ?? element.dataset.label ?? element.dataset.alt
  }));
  const zhTitle = document.title;
  const description = $('meta[name="description"]');
  const zhDescription = description.content;
  const zhHelp = $('#install-help').href;
  const zhCredits = $('#credits').href;

  function setLanguage(english) {
    root.lang = english ? 'en' : 'zh-CN';
    for (const {element, attribute, zh, en} of localised) {
      const value = english ? en : zh;
      if (attribute) element.setAttribute(attribute, value);
      else element.textContent = value;
    }
    $('#install-help').href = english ? 'https://github.com/TerryZheng233/Klik./blob/main/README.md#install-klik' : zhHelp;
    $('#credits').href = english ? 'https://github.com/TerryZheng233/Klik./blob/main/README.md#screenshot-credits' : zhCredits;
    document.title = english ? 'Klik. — Take a shot. Stay in flow.' : zhTitle;
    description.content = english ? 'A free, open-source screenshot app for Mac. Capture, annotate, scroll and copy text without leaving the app you’re in.' : zhDescription;
    for (const button of $$('.tools button, #reset, #language')) {
      button.title = button.getAttribute('aria-label') || button.textContent.trim();
    }
    for (const link of $$('.download')) link.title = $('#system').textContent.trim();
    window.dispatchEvent(new Event('klik:language'));
  }

  setLanguage(root.lang === 'en');
  language.addEventListener('click', () => {
    setLanguage(root.lang !== 'en');
    const url = new URL(location.href);
    if (root.lang === 'en') url.searchParams.set('lang', 'en');
    else url.searchParams.delete('lang');
    try { history.replaceState(null, '', url); } catch { /* Sandboxed previews can block URL changes. */ }
  });

  const menu = $('#menu');
  const nav = $('#navigation');
  function toggleMenu(open) {
    menu.setAttribute('aria-expanded', String(open));
    nav.classList.toggle('open', open);
    menu.querySelector('use').setAttribute('href', open ? '#i-x' : '#i-menu');
  }
  menu.addEventListener('click', e => {
    const open = !nav.classList.contains('open');
    toggleMenu(open);
    if (open && !e.detail) nav.querySelector('a').focus();
  });
  document.addEventListener('click', e => {
    if (!menu.contains(e.target) && nav.classList.contains('open')) toggleMenu(false);
  });
  document.addEventListener('keydown', e => {
    if (e.key === 'Escape' && nav.classList.contains('open')) { toggleMenu(false); menu.focus(); }
  });
  document.addEventListener('focusin', e => {
    if (nav.classList.contains('open') && !nav.contains(e.target) && e.target !== menu) toggleMenu(false);
  });
  matchMedia('(max-width:635px)').addEventListener('change', () => toggleMenu(false));

  const features = $$('.feature-list button');
  const shots = $$('.shot');
  function switchFeature(active) {
    features.forEach((button, index) => {
      button.setAttribute('aria-expanded', String(active === index));
      shots[index].hidden = active !== index;
      if (index === active) shots[index].querySelector('img').loading = 'eager';
    });
  }
  features.forEach((button, index) => {
    button.addEventListener('click', () => switchFeature(index));
    button.addEventListener('keydown', event => {
      const delta = {ArrowRight:1, ArrowLeft:-1, ArrowDown:1, ArrowUp:-1}[event.key];
      if (!delta) return;
      event.preventDefault();
      const next = (index + delta + features.length) % features.length;
      switchFeature(next);
      features[next].focus();
    });
  });

  const dialog = $('#lightbox');
  const picture = dialog.querySelector('img');
  const save = dialog.querySelector('a');
  let pngURL;
  function showPicture(src, alt, downloadable = false) {
    picture.src = src;
    picture.alt = alt;
    save.hidden = dialog.querySelector('p').hidden = !downloadable;
    dialog.classList.toggle('preview', downloadable);
    if (downloadable) {
      pngURL = src;
      save.href = src;
    }
    dialog.showModal();
  }
  shots.forEach(button => button.addEventListener('click', () => {
    const image = button.querySelector('img');
    showPicture(image.currentSrc || image.src, image.alt);
  }));
  window.addEventListener('klik:preview', e => showPicture(e.detail, root.lang === 'en' ? 'Your selection' : '你的选区', true));
  dialog.querySelector('button').addEventListener('click', () => dialog.close());
  dialog.addEventListener('click', e => { if (e.target === dialog) dialog.close(); });
  dialog.addEventListener('close', () => {
    picture.removeAttribute('src');
    if (pngURL) {
      URL.revokeObjectURL(pngURL);
      save.removeAttribute('href');
      pngURL = null;
    }
  });

  const combos = $$('.key-list button');
  const caps = $('#caps');
  const keyNames = {option:['⌥','option'],command:['⌘','command'],space:['','space'],return:['↵','return']};
  function showKeys(combo) {
    combos.forEach(button => button.setAttribute('aria-pressed', String(button === combo)));
    const keys = combo.dataset.keys.split(',').map(name => {
      const cap = document.createElement('span');
      cap.className = 'key';
      if (keyNames[name]) {
        cap.classList.add('wide');
        cap.textContent = keyNames[name][0];
        const label = document.createElement('small');
        label.textContent = keyNames[name][1];
        cap.append(label);
      } else if (name === 'click') {
        cap.classList.add('click');
        cap.append(combo.querySelector('svg').cloneNode(true));
      } else {
        cap.textContent = name;
        if (name === 'esc') cap.classList.add('letter');
      }
      return cap;
    });
    caps.replaceChildren(...keys);
  }
  combos.forEach(combo => {
    combo.addEventListener('click', () => showKeys(combo));
    combo.addEventListener('pointerenter', e => {
      if (e.pointerType === 'mouse' && combo.getAttribute('aria-pressed') !== 'true') showKeys(combo);
    });
    combo.addEventListener('focus', () => {
      if (combo.matches(':focus-visible')) showKeys(combo);
    });
  });

  if ('IntersectionObserver' in window) {
    const observer = new IntersectionObserver(entries => {
      for (const {target, isIntersecting} of entries) {
        if (!isIntersecting) continue;
        target.classList.add('arrived');
        observer.unobserve(target);
      }
    }, {threshold:0.12});
    $$('.features,.shortcuts,.faq,.outro').forEach(element => observer.observe(element));
  }
})();

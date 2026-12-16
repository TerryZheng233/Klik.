// The demo only operates on the illustrated wallpaper. It never requests screen access.
(() => {
  'use strict';
  const $ = selector => document.querySelector(selector);
  const studio = $('#studio');
  const area = $('#canvas-area');
  const image = $('#landscape');
  const overlay = $('#ink');
  const ink = overlay.getContext('2d');
  const loupe = $('#loupe');
  const lens = loupe.querySelector('canvas').getContext('2d');
  const frame = $('#selection');
  const size = frame.querySelector('.dimensions');
  const toolbar = $('#tools');
  const toolButtons = [...document.querySelectorAll('[data-tool]')];
  const cursor = $('.pointer');
  const pulse = $('.pulse');
  const player = $('#play');
  const result = $('.demo-result');
  const cutout = $('#cutout');
  const reduce = matchMedia('(prefers-reduced-motion: reduce)');
  const colours = ['#ff5146', '#fffef3', '#e1ff59', '#1678ff', '#1c2419'];
  const t = (zh, en) => document.documentElement.lang === 'en' ? en : zh;
  const clamp = (n, min, max) => Math.min(Math.max(n, min), max);
  const mix = (a, b, r) => a + (b - a) * r;
  const ease = n => 1 - (1 - n) ** 3;
  const pointBetween = (a, b, r) => ({x: mix(a.x, b.x, r), y: mix(a.y, b.y, r)});
  const rectFrom = (a, b) => ({x:Math.min(a.x,b.x), y:Math.min(a.y,b.y), w:Math.abs(b.x-a.x), h:Math.abs(b.y-a.y)});
  const within = (p, r) => ({x:clamp(p.x,r.x,r.x+r.w), y:clamp(p.y,r.y,r.y+r.h)});
  const endOf = r => ({x:r.x+r.w, y:r.y+r.h});
  const usable = rect => rect && rect.w >= 1 && rect.h >= 1;
  let view, rect, drag, draft, tool, animation, toastTimer;
  let marks = [], future = [], colour = 0, pristine = true;
  let ready = false, renderID = 0, clickedInFrame = false;

  // Rectangles and annotations use the original image's pixel grid. Object-fit
  // crops the sides on phones, so CSS pixels alone would export the wrong area.
  function measure() {
    const width = area.clientWidth, height = area.clientHeight;
    const scale = Math.max(width / image.naturalWidth, height / image.naturalHeight);
    const w = Math.floor(width / scale), h = Math.floor(height / scale);
    return {width, height, scale, w, h, x: Math.round((image.naturalWidth - w) * .54),
      y: Math.round((image.naturalHeight - h) / 2)};
  }
  function startRect() {
    const w = Math.round(Math.min(view.w * .73, Math.max(view.w * .46, view.h * 1.06)));
    const top = clamp(97 - view.y, 35 / view.scale, view.h * .15);
    return {x: view.x + Math.round((view.w - w) * .52), y: view.y + Math.round(top),
      w, h: Math.round(view.h * .712 - top)};
  }
  function fit(r) {
    const w = Math.min(view.w, r.w), h = Math.min(view.h, r.h);
    return {w,h, x:clamp(r.x,view.x,view.x+view.w-w), y:clamp(r.y,view.y,view.y+view.h-h)};
  }
  function eventPoint(event) {
    const bounds = area.getBoundingClientRect();
    return within({
      x: view.x + Math.round((event.clientX - bounds.left) * view.w / bounds.width),
      y: view.y + Math.round((event.clientY - bounds.top) * view.h / bounds.height)
    }, view);
  }
  const localPoint = p => ({x:(p.x-view.x)*view.scale, y:(p.y-view.y)*view.scale});
  // Match Klik's fourfold loupe, sampling only the underlying landscape.
  function magnify(p, handle = '') {
    const {x,y} = localPoint(p);
    const side = view.width < 550 ? 80 : 112, gap = 22;
    const place = (at,limit) => clamp(at+gap+side <= limit-6 ? at+gap : at-gap-side,6,limit-side-6);
    // During playback the sample always travels down and right. Keep the
    // loupe below it so it doesn't jump across the balloon near the end.
    const left = animation?.full ? clamp(x+(view.width < 550 ? -gap-side : gap),6,view.width-side-6) : place(x,view.width);
    const top = animation?.full ? Math.min(y+gap,view.height-side-6) : place(y,view.height);
    const sample = within(p,rect);
    if (handle.includes('w')) sample.x = rect.x;
    if (handle.includes('e')) sample.x = rect.x+rect.w;
    if (handle.includes('n')) sample.y = rect.y;
    if (handle.includes('s')) sample.y = rect.y+rect.h;
    const r = side / (8*view.scale);
    const pixels = lens.canvas.width;
    lens.clearRect(0,0,pixels,pixels);
    lens.imageSmoothingEnabled = false;
    lens.drawImage(image,sample.x-r,sample.y-r,2*r,2*r,0,0,pixels,pixels);
    Object.assign(loupe.style,{left:left+'px',top:top+'px',
      width:side+'px',height:side+'px'});
    loupe.hidden = false;
  }
  function position() {
    frame.hidden = toolbar.hidden = !usable(rect);
    if (frame.hidden) return;
    const {x,y} = localPoint(rect);
    const w = rect.w * view.scale, h = rect.h * view.scale;
    Object.assign(frame.style, {left:x+'px', top:y+'px', width:w+'px', height:h+'px'});
    size.textContent = Math.round(rect.w) + ' × ' + Math.round(rect.h);
    size.classList.toggle('inset', y < 36);
    size.style.left = clamp(y < 36 ? 8 : -1, 4 - x, view.width - x - 102) + 'px';
    const barHeight = toolbar.offsetHeight, inset = toolbar.offsetWidth / 2 + 6;
    const barX = clamp(x + w / 2, inset, view.width - inset);
    const below = y + h + (view.width < 550 ? 12 : 17);
    const above = y - barHeight - 14;
    const barY = below + barHeight <= view.height - 7 ? below :
      above >= 5 ? above : view.height - barHeight - 12;
    if (barY === above) size.classList.add('inset');
    toolbar.style.left = barX + 'px';
    toolbar.style.top = barY + 'px';
  }

  function strokePath(points, progress = 1) {
    const last = (points.length - 1) * progress;
    ink.beginPath();
    ink.moveTo(points[0].x, points[0].y);
    for (let i = 1; i <= last; i++) ink.lineTo(points[i].x,points[i].y);
    const index = Math.floor(last);
    if (last > index) {
      const tip = pointBetween(points[index],points[index+1],last-index);
      ink.lineTo(tip.x,tip.y);
    }
    ink.stroke();
  }

  // A curved white ink stroke, drawn in the sample selection on the way in.
  function exampleArrow() {
    const tip = {x:890, y:263};
    const span = Math.min(255, tip.x - rect.x - 39);
    const start = {x:tip.x-span, y:tip.y + span * .47};
    const control = {x:tip.x-span*.46, y:tip.y + span*.71};
    const points = Array.from({length:51}, (_,i) => {
      const n = i/50;
      return pointBetween(pointBetween(start,control,n),pointBetween(control,tip,n),n);
    });
    return {kind:'curve', points, width:Math.min(8, span*.048), colour:'#fffef2'};
  }
  function arrowHead(a,b,length) {
    const angle = Math.atan2(b.y-a.y, b.x-a.x);
    const side = delta => ({x:b.x-Math.cos(angle+delta)*length,y:b.y-Math.sin(angle+delta)*length});
    strokePath([side(-.57), b, side(.57)]);
  }
  const tiles = document.createElement('canvas');
  const tileContext = tiles.getContext('2d');
  function draw(mark) {
    const {kind, a, b, points, width, colour} = mark;
    ink.lineCap = ink.lineJoin = 'round';
    ink.strokeStyle = ink.fillStyle = colour;
    ink.lineWidth = width;
    if (kind === 'curve') {
      const n = mark.progress ?? 1;
      ink.save();
      ink.shadowColor = '#122d3f36';
      ink.shadowBlur = 4;
      ink.shadowOffsetY = 2;
      strokePath(points, Math.min(1, n*1.12));
      if (n > .89) arrowHead(points.at(-6), points.at(-1), 5 * width * (n-.89)/.11);
      ink.restore();
      return;
    }
    if (kind === 'pen') {
      if (points.length === 1) {
        ink.beginPath(); ink.arc(points[0].x, points[0].y, width/2, 0, Math.PI*2); ink.fill();
      } else strokePath(points);
      return;
    }
    const r = rectFrom(a,b);
    if (kind === 'arrow') {
      strokePath([a,b]);
      arrowHead(a,b,Math.min(4.6*width, Math.hypot(r.w,r.h)*.42));
    } else if (kind === 'circle') {
      ink.beginPath();
      ink.ellipse(r.x+r.w/2, r.y+r.h/2, r.w/2, r.h/2, 0, 0, Math.PI*2);
      ink.stroke();
    } else if (kind === 'rect') {
      ink.strokeRect(r.x,r.y,r.w,r.h);
    } else if (kind === 'mosaic' && usable(r)) {
      tiles.width = Math.max(1,Math.round(r.w / (width * 2.3)));
      tiles.height = Math.max(1,Math.round(r.h / (width * 2.3)));
      tileContext.drawImage(image,r.x,r.y,r.w,r.h,0,0,tiles.width,tiles.height);
      ink.save();
      ink.imageSmoothingEnabled = false;
      ink.drawImage(tiles,r.x,r.y,r.w,r.h);
      ink.restore();
    }
  }
  function repaint() {
    if (renderID) cancelAnimationFrame(renderID);
    renderID = 0;
    ink.clearRect(0,0,overlay.width,overlay.height);
    if (usable(rect)) {
      ink.save();
      ink.beginPath();
      ink.rect(rect.x,rect.y,rect.w,rect.h);
      ink.clip();
      marks.forEach(draw);
      if (draft) draw(draft);
      ink.restore();
    }
    $('#undo').disabled = !marks.length;
    $('#redo').disabled = !future.length;
  }
  function invalidate() {
    if (!renderID) renderID = requestAnimationFrame(repaint);
  }
  function drawSelection(canvas) {
    const {x,y,w,h} = rect;
    canvas.width = w;
    canvas.height = h;
    const ctx = canvas.getContext('2d');
    ctx.drawImage(image, x,y,w,h, 0,0,w,h);
    ctx.drawImage(overlay, x,y,w,h, 0,0,w,h);
    return canvas;
  }
  function setTool(next) {
    tool = next;
    area.classList.toggle('drawing', Boolean(next));
    toolButtons.forEach(button => button.setAttribute('aria-pressed', String(button.dataset.tool === next)));
    $('#hint span').textContent = !rect
      ? t('拖动框选，或点右侧重置', 'Drag to select, or reset the example.')
      : next
      ? t('在选区内拖动标注，再点一次工具可退出', 'Drag inside the selection. Tap the tool again to exit.')
      : t('在图中拖一拖，试试框选和标注', 'Drag on the picture to try Klik.');
  }
  function reset(example = true) {
    marks = []; future = []; draft = null; drag = null;
    rect = startRect();
    colour = 0;
    $('#colour').style.setProperty('--colour', colours[colour]);
    pristine = example;
    if (example) marks.push(exampleArrow());
    setTool(null);
    studio.classList.remove('dragging');
    position();
    repaint();
    placeCursor(localPoint(endOf(rect)));
    cursor.style.opacity = example ? '1' : '0';
  }
  function unselect() {
    rect = null; marks = []; future = []; draft = null; drag = null;
    setTool(null);
    studio.classList.remove('dragging');
    position();
    repaint();
    area.focus({preventScroll:true});
  }
  function undo(forward) {
    const source = forward ? future : marks;
    const target = forward ? marks : future;
    if (!source.length) return;
    target.push(source.pop());
    repaint();
  }

  function resizeRect(r, handle, dx, dy) {
    const minimum = Math.ceil(32 / view.scale);
    let {x:left,y:top}=r, {x:right,y:bottom}=endOf(r);
    if (handle.includes('w')) left = clamp(left+dx, view.x, right-minimum);
    if (handle.includes('e')) right = clamp(right+dx, left+minimum, view.x+view.w);
    if (handle.includes('n')) top = clamp(top+dy, view.y, bottom-minimum);
    if (handle.includes('s')) bottom = clamp(bottom+dy, top+minimum, view.y+view.h);
    return rectFrom({x:left,y:top},{x:right,y:bottom});
  }

  function takeOver() {
    if (animation) stopAnimation(true);
    pristine = false;
    cursor.style.opacity = '0';
    $('.toast').classList.remove('show');
  }
  area.addEventListener('pointerdown', e => {
    if (!ready || drag || e.button !== 0 || !e.isPrimary) return;
    clickedInFrame = false;
    if (animation?.full) { stopAnimation(true); return; }
    const opening = !!animation;
    takeOver();
    const start = eventPoint(e);
    const target = opening ? document.elementFromPoint(e.clientX,e.clientY) || e.target : e.target;
    const handle = target.dataset.handle;
    const kind = handle ? 'resize' : !frame.contains(target) ? 'select' : tool ? 'draw' : 'move';
    drag = {id:e.pointerId, start, rect, handle, kind, moved:false, previousMarks:marks, previousFuture:future};
    area.setPointerCapture(e.pointerId);
    area.focus({preventScroll:true});
    if (kind === 'draw') {
      const a = within(start,rect);
      draft = {kind:tool, a, b:a, points:[a], width:Math.max(4,3.4/view.scale), colour:colours[colour]};
    }
  });
  function dragTo(event) {
    if (!drag || event.pointerId !== drag.id) return;
    const {start,rect:original,handle,kind} = drag;
    let p = eventPoint(event);
    const dx = p.x-start.x, dy = p.y-start.y;
    if (!drag.moved && Math.hypot(dx,dy) * view.scale < 3) return;
    if (!drag.moved) {
      drag.moved = true;
      studio.classList.add('dragging');
      if (kind === 'select') { marks = []; future = []; }
    }
    if (kind === 'move') {
      rect = fit({...original, x:original.x+dx, y:original.y+dy});
    } else if (kind === 'resize') {
      rect = resizeRect(original,handle,dx,dy);
    } else if (kind === 'select') {
      if (event.shiftKey) {
        const d = Math.min(Math.abs(dx),Math.abs(dy));
        p = {x:start.x + d*Math.sign(dx), y:start.y + d*Math.sign(dy)};
      }
      rect = rectFrom(start,p);
    } else {
      draft.b = within(p,rect);
      if (tool === 'pen') draft.points.push(draft.b);
    }
    if (kind !== 'draw') position();
    if (kind === 'select' || kind === 'resize') magnify(p,handle);
    invalidate();
  }
  function finishDrag(cancelled) {
    if (!drag) return;
    const {id,kind,moved,start} = drag;
    clickedInFrame = kind === 'move' && !moved && !cancelled;
    const tooSmall = kind === 'select' && moved && Math.min(rect.w,rect.h)*view.scale < 32;
    if (cancelled || tooSmall) {
      rect = drag.rect;
      marks = drag.previousMarks;
      future = drag.previousFuture;
      if (tooSmall) notify(t('选区太小，请再拖大一点', 'Drag a little further to select.'));
    } else if (kind === 'draw' && (moved || tool === 'pen')) {
      marks.push(draft);
      future = [];
    } else if (kind === 'select' && !moved && !rect) {
      const {w,h} = startRect();
      rect = fit({x:Math.round(start.x-w/2),y:Math.round(start.y-h/2),w,h});
    }
    if (kind === 'select' && !cancelled && !tooSmall && rect) setTool(null);
    drag = draft = null;
    loupe.hidden = true;
    studio.classList.remove('dragging');
    if (area.hasPointerCapture(id)) area.releasePointerCapture(id);
    position();
    repaint();
  }
  area.addEventListener('pointermove', dragTo);
  area.addEventListener('pointerup', e => {
    if (drag?.id !== e.pointerId) return;
    dragTo(e);
    finishDrag(false);
  });
  for (const type of ['lostpointercapture','pointercancel']) {
    area.addEventListener(type, e => { if (drag?.id === e.pointerId) finishDrag(true); });
  }
  area.addEventListener('dblclick', () => {
    // Pointer capture retargets clicks to the canvas, even inside the frame.
    if (clickedInFrame && !tool) exportSelection('copy');
  });
  area.addEventListener('pointerenter', e => {
    if (!animation && e.pointerType === 'mouse') cursor.style.opacity = '0';
  });

  function notify(message, duration = 2200) {
    const toast = $('.toast');
    toast.textContent = message;
    toast.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toast.classList.remove('show'), duration);
  }
  function makePNG() {
    const canvas = drawSelection(document.createElement('canvas'));
    return new Promise((resolve, reject) => {
      canvas.toBlob(blob => blob ? resolve(blob) : reject(new Error('No PNG')), 'image/png');
    });
  }
  async function exportSelection(destination) {
    if (!ready || !usable(rect) || drag || animation) return;
    takeOver();
    try {
      const blobPromise = makePNG();
      if (destination === 'copy' && navigator.clipboard?.write && window.ClipboardItem) {
        // Safari needs write() to run in the original click handler.
        try {
          await navigator.clipboard.write([new ClipboardItem({'image/png':blobPromise})]);
          notify(t('选区已复制', 'Selection copied'));
          return;
        } catch { /* Show a preview for manual copy if the browser refuses access. */ }
      }
      const url = URL.createObjectURL(await blobPromise);
      if (destination === 'save') {
        const link = document.createElement('a');
        link.download = 'Klik.png';
        link.href = url;
        link.click();
        setTimeout(() => URL.revokeObjectURL(url), 30000);
        notify(t('已生成 Klik.png', 'Klik.png is ready'));
      } else {
        window.dispatchEvent(new CustomEvent('klik:preview', {detail:url}));
      }
    } catch {
      notify(t('浏览器未能导出这张图，请打开独立版重试', 'Export unavailable. Try the standalone page.'), 3900);
    }
  }

  toolbar.addEventListener('click', e => {
    const button = e.target.closest('button');
    if (!ready || animation || !button || button.disabled) return;
    takeOver();
    if (button.dataset.tool) {
      const next = button.dataset.tool;
      setTool(tool === next ? null : next);
    } else if (button.id === 'colour') {
      colour = (colour+1)%colours.length;
      button.style.setProperty('--colour',colours[colour]);
    } else if (button.id === 'undo' || button.id === 'redo') undo(button.id === 'redo');
    else if (button.id === 'dismiss') unselect();
    else exportSelection(button.id);
  });
  $('#reset').addEventListener('click', () => {
    if (!ready) return;
    stopAnimation(false);
    finishDrag(true);
    reset();
    $('.toast').classList.remove('show');
  });
  studio.addEventListener('keydown', e => {
    if (!ready || e.isComposing) return;
    if (e.key === 'Escape') {
      if (animation) stopAnimation(true);
      else if (drag) finishDrag(true);
      else if (tool) setTool(null);
      else if (rect) unselect();
      else reset();
      cursor.style.opacity='0';
    } else if (!animation && !drag && (e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'z') {
      e.preventDefault();
      takeOver(); undo(e.shiftKey);
    } else if (e.target === area && !animation && !drag && rect &&
               !e.metaKey && !e.ctrlKey && e.key.startsWith('Arrow')) {
      e.preventDefault();
      takeOver();
      const step = e.altKey ? 1 : Math.round(6 / view.scale);
      const dx = (Number(e.key === 'ArrowRight') - Number(e.key === 'ArrowLeft')) * step;
      const dy = (Number(e.key === 'ArrowDown') - Number(e.key === 'ArrowUp')) * step;
      rect = e.shiftKey ? resizeRect(rect,dx ? 'e' : 's',dx,dy) :
        fit({...rect,x:rect.x+dx,y:rect.y+dy});
      position();
      repaint();
    } else if (e.target === area && e.key === 'Enter' && !e.repeat) {
      if (rect) exportSelection('copy');
      else reset();
    }
  });

  // A single pass, with an editable resting frame. Replaying the walkthrough
  // temporarily borrows the workspace and never reads or writes the clipboard.
  function placeCursor(p) {
    cursor.style.left=p.x+'px';
    cursor.style.top=p.y+'px';
  }
  function clickAt(p) {
    if (reduce.matches) return;
    pulse.style.left=p.x+'px';
    pulse.style.top=p.y+'px';
    pulse.animate([{opacity:.98,scale:.25},{opacity:0,scale:1.12}],
      {duration:410,easing:'ease-out'});
  }
  function playerLabel() {
    const playing = animation?.full;
    player.querySelector('span').textContent = playing ? t('停止演示','Stop demo') : t('观看演示','Watch demo');
    player.querySelector('use').setAttribute('href', playing ? '#i-stop' : '#i-play');
  }
  function stopAnimation(restore) {
    if (!animation) return;
    const {saved, id} = animation;
    cancelAnimationFrame(id);
    animation = null;
    loupe.hidden = true;
    studio.classList.remove('playing','demo-selecting','show-result');
    toolbar.inert = false;
    toolbar.querySelectorAll('.aim').forEach(button => button.classList.remove('aim'));
    cursor.style.opacity = '0';
    result.style.opacity = '0';
    result.style.transform = '';
    if (restore) {
      rect = saved.rect;
      marks = saved.marks;
      future = saved.future;
      pristine = saved.pristine;
      colour = saved.colour;
      setTool(saved.tool);
      $('#colour').style.setProperty('--colour',colours[colour]);
      position();
      repaint();
      if (pristine && rect) {
        placeCursor(localPoint(endOf(rect)));
        cursor.style.opacity = '1';
      }
    }
    playerLabel();
  }
  function play(full) {
    if (!ready) return;
    finishDrag(true);
    stopAnimation(true);
    const saved = {rect,marks,future,tool,colour,pristine};
    const target = startRect();
    const origin = localPoint(target);
    const end = localPoint(endOf(target));
    const minimal = reduce.matches;
    const stageBounds = studio.getBoundingClientRect();
    if (full && (stageBounds.top < 0 || stageBounds.bottom > innerHeight)) {
      studio.scrollIntoView({behavior:minimal ? 'instant' : 'smooth',block:'nearest'});
    }
    reset(false);
    const arrow = exampleArrow();
    const from = localPoint(arrow.points[0]), to = localPoint(arrow.points.at(-1));
    const toolSpot = button => ({
      x:toolbar.offsetLeft - toolbar.offsetWidth/2 + button.offsetLeft + button.offsetWidth/2,
      y:toolbar.offsetTop + button.offsetTop + button.offsetHeight/2
    });
    const pen = $('[data-tool="pen"]'), check = $('#copy');
    const penPoint = toolSpot(pen), checkPoint = toolSpot(check);
    const initial = performance.now();
    animation = {saved,full};
    studio.classList.add('playing');
    toolbar.inert = true;
    $('.toast').classList.remove('show');
    cursor.style.opacity = minimal ? '0' : '1';
    playerLabel();
    let penClicked = false, copied = false, completedSelection = false, lastProgress = -1;
    function frameAt(now) {
      if (!animation) return;
      const ms = Math.max(0,now-initial);
      const progress = (start, duration) => clamp((ms-start)/duration,0,1);
      const glide = (a,b,start,duration) => {
        const n=progress(start,duration);
        return pointBetween(a,b,n*n*(3-2*n));
      };
      const selectTime = full ? 1280 : 680;
      if (!completedSelection) {
        const amount = minimal ? 1 : ease(progress(full ? 250 : 0,selectTime));
        const n = full ? .025 + .975*amount : .18 + .82*amount;
        rect = {...target,w:Math.round(target.w*n),h:Math.round(target.h*n)};
        position();
        studio.classList.toggle('demo-selecting', amount<1);
        placeCursor(localPoint(endOf(rect)));
        completedSelection = amount===1;
        if (full && ms >= 250 && !completedSelection) magnify(endOf(rect));
        else loupe.hidden = true;
        if (completedSelection) clickAt(end);
      }
      if (full && completedSelection && ms < 2160) {
        placeCursor(glide(end,penPoint,1580,520));
      }
      if (full && ms >= 2160 && !penClicked) {
        penClicked = true;
        pen.classList.add('aim');
        $('#colour').style.setProperty('--colour',arrow.colour);
        clickAt(penPoint);
      }
      if (full && ms >= 2160 && ms < 2880) {
        placeCursor(glide(penPoint,from,2280,570));
      }
      const n = minimal ? Number(ms>=2600) : ease(progress(full?2880:745,full?920:690));
      if (n > 0 && n !== lastProgress) {
        marks = [{...arrow,progress:n}];
        repaint();
        if (full) placeCursor(localPoint(arrow.points[Math.floor(50*Math.min(1,n*1.12))]));
        lastProgress = n;
      }
      if (full && ms >= 3800 && ms < 4740) {
        placeCursor(glide(to,checkPoint,3930,690));
        check.classList.toggle('aim',ms>4530);
      }
      if (full && ms >= 4740 && !copied) {
        copied = true;
        clickAt(checkPoint);
        drawSelection(cutout);
        cutout.style.width = target.w*view.scale+'px';
        cursor.style.opacity = '0';
        studio.classList.add('show-result');
      }
      if (copied) {
        const opacity = minimal ? 1 : ease(progress(4740,400))*(1-progress(6000,320));
        result.style.opacity=String(opacity);
        if (!minimal) {
          const enter=ease(progress(4740,520));
          const exit=progress(6000,320);
          result.style.transform='translateY('+(-14*(1-enter)+exit*24)+'px) scale('+(mix(.91,1.04,enter)-exit*.12)+')';
        }
      }
      if (ms >= (full ? 6340 : 1460)) { stopAnimation(true); return; }
      animation.id = requestAnimationFrame(frameAt);
    }
    frameAt(initial);
  }

  player.addEventListener('click', () => animation?.full ? stopAnimation(true) : play(true));
  document.addEventListener('keydown', e => {
    if (e.key === 'Escape' && animation) stopAnimation(true);
  });
  document.addEventListener('visibilitychange', () => { if (document.hidden) stopAnimation(true); });
  reduce.addEventListener('change', () => stopAnimation(true));
  window.addEventListener('klik:language', () => {
    playerLabel();
    setTool(tool);
    if (ready) position();
  });
  function initialise() {
    if (ready || !image.naturalWidth) return;
    ready = true;
    overlay.width=image.naturalWidth;
    overlay.height=image.naturalHeight;
    view=measure();
    reset();
    new ResizeObserver(() => {
      const next=measure();
      if (next.width===view.width && next.height===view.height) return;
      stopAnimation(true);
      finishDrag(true);
      view=next;
      if (pristine) reset();
      else if (rect) { rect=fit(rect); position(); repaint(); }
    }).observe(area);
    if (!reduce.matches && !document.hidden) play(false);
  }
  if (image.complete) initialise();
  else image.addEventListener('load', initialise, {once:true});
})();

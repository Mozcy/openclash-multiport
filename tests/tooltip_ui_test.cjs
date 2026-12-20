const assert = require('assert');
const {boot, tick} = require('./latency_ui_test.cjs');

(async () => {
  const t = await boot({liveMutations:true});
  t.window.innerWidth = 360; t.window.innerHeight = 240;
  t.window.HTMLElement.prototype.getBoundingClientRect = function () {
    return this.id === 'oc-mp-tooltip' ? {width:220, height:90} :
      {left:330, top:2, right:358, bottom:24, width:28, height:22};
  };
  const hover = el => el.dispatchEvent(new t.window.Event('pointerover', {bubbles:true}));
  const tip = () => t.document.getElementById('oc-mp-tooltip');
  const edit = t.$('rows').children[0].querySelector('[aria-label="编辑"]');
  edit.setAttribute('aria-describedby', 'existing-help');
  assert(edit.disabled);
  assert(!edit.hasAttribute('title'), 'no native browser tooltip');
  hover(edit);
  assert(!tip().hidden && tip().textContent.includes('默认混合代理不可编辑'));
  assert.equal(edit.getAttribute('aria-describedby'), 'existing-help oc-mp-tooltip');
  assert.equal(tip().style.left, '132px', 'clamped to viewport right edge');
  assert.equal(tip().style.top, '32px', 'flipped below a control near the top');
  const esc = new t.window.Event('keydown'); esc.key = 'Escape'; t.document.dispatchEvent(esc);
  assert(tip().hidden);
  assert.equal(edit.getAttribute('aria-describedby'), 'existing-help');

  const eye = t.$('toggle-password'); t.$('dialog').setAttribute('open', '');
  eye.dispatchEvent(new t.window.Event('focusin', {bubbles:true}));
  assert.equal(tip().parentNode, t.$('dialog'), 'hint stays in the active modal');
  eye.title = '隐藏密码'; await tick();
  assert.equal(tip().textContent, '隐藏密码', 'dynamic title changes update hint');
  assert(!eye.hasAttribute('title'));
  // linkedom does not implement capture propagation for non-bubbling events.
  t.$('dialog').dispatchEvent(new t.window.Event('close', {bubbles:true}));
  assert(tip().hidden);

  hover(t.latency(1).querySelector('button'));
  assert(tip().hidden, 'loading latency has no hover hint');
  await t.finishAll();
  const success = t.latency(1).querySelector('button');
  assert(!success.hasAttribute('title') && !success.hasAttribute('data-oc-mp-tooltip'));
  assert(!t.latency(1).hasAttribute('data-oc-mp-tooltip'), 'cell has no fallback success hint');
  hover(success);
  success.dispatchEvent(new t.window.Event('focusin', {bubbles:true}));
  assert(tip().hidden, 'successful latency has no hover or focus hint');
  success.click(); await tick();
  assert(t.latency(1).querySelector('.oc-mp-delay-spinner'), 'success remains clickable to refresh');
  await t.finish('delay', 'mp_1', {delay:null, note:'连接失败\n<img src=x onerror=alert(1)>'});
  const delay = t.latency(1).querySelector('button');
  assert.equal(delay.textContent, '-');
  hover(delay);
  assert(!tip().hidden && tip().textContent.includes('连接失败'));
  assert(!tip().textContent.includes('测速节点'), 'only the failure reason is shown');
  assert.equal(tip().children.length, 2);
  assert(!tip().querySelector('img'), 'untrusted node text cannot inject HTML');
  assert(tip().textContent.includes('<img'));
  t.latency(2).querySelector('button').click(); await tick();
  assert(tip().hidden, 'row replacement dismisses detached tooltip');
  assert(t.document.getElementById('copy_address').hasAttribute('title'), 'other OpenClash cards untouched');
  await t.finishAll();
  console.log('PASS: tooltips, disabled controls, focus/Escape, modal placement, bounds, live updates and safe text');
})().catch(error => { console.error(error); process.exitCode = 1; });

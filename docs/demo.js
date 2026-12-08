const examples = {
  slack: {
    tab: { zh: 'Slack', en: 'Slack' },
    context: { zh: '同步排查进度', en: 'Share a debugging update' },
    input: '我还在查 staging 上那个 timeout，下午两点前给大家个更新。',
    output: "I'm still looking into the timeout on staging. I'll post an update by 2 p.m.",
  },
  pr: {
    tab: { zh: 'GitHub PR', en: 'GitHub PR' },
    context: { zh: '给缓存改动提审查意见', en: 'Review a change to caching' },
    input: '这个 cache key 里能加上 tenant ID 吗？不然不同租户的请求可能拿到同一份缓存。',
    output: 'Could we include the tenant ID in the cache key? Otherwise, requests from different tenants could share a cached response.',
  },
  editor: {
    tab: { zh: '编辑器', en: 'Editor' },
    context: { zh: '给编辑器里的编程助手下指令', en: 'Give a coding assistant a task' },
    input: '给这个 upload handler 加个文件大小校验，超过 10 MB 就返回 413。',
    output: 'Add a file size check to the upload handler and return HTTP 413 for files over 10 MB.',
  },
};

let demoCount = 0;

export function initDemo(container, { getLanguage }) {
  const tabs = Array.from(container.querySelectorAll('[data-demo]')).filter((tab) =>
    Object.hasOwn(examples, tab.dataset.demo)
  );
  const panel = container.querySelector('[data-demo-panel]');
  const context = container.querySelector('[data-demo-context]');
  const input = container.querySelector('[data-demo-input]');
  const output = container.querySelector('[data-demo-output]');
  if (!tabs.length || !panel || !context || !input || !output) return () => {};

  const idPrefix = `umic-demo-${++demoCount}`;
  let active = tabs.find((tab) => tab.getAttribute('aria-selected') === 'true') ?? tabs[0];
  panel.id ||= `${idPrefix}-panel`;
  panel.setAttribute('role', 'tabpanel');
  panel.tabIndex = 0;

  function render() {
    const language = getLanguage().toLowerCase().startsWith('zh') ? 'zh' : 'en';
    for (const tab of tabs) {
      const isActive = tab === active;
      tab.textContent = examples[tab.dataset.demo].tab[language];
      tab.setAttribute('aria-selected', String(isActive));
      tab.tabIndex = isActive ? 0 : -1;
    }

    const example = examples[active.dataset.demo];
    panel.setAttribute('aria-labelledby', active.id);
    context.textContent = example.context[language];
    input.textContent = example.input;
    output.textContent = example.output;
  }

  tabs.forEach((tab, index) => {
    tab.id ||= `${idPrefix}-${tab.dataset.demo}`;
    tab.setAttribute('role', 'tab');
    tab.setAttribute('aria-controls', panel.id);

    tab.addEventListener('click', () => {
      active = tab;
      render();
    });

    tab.addEventListener('keydown', (event) => {
      let next;
      switch (event.key) {
        case 'ArrowLeft':
          next = (index + tabs.length - 1) % tabs.length;
          break;
        case 'ArrowRight':
          next = (index + 1) % tabs.length;
          break;
        case 'Home':
          next = 0;
          break;
        case 'End':
          next = tabs.length - 1;
          break;
        default:
          return;
      }

      event.preventDefault();
      active = tabs[next];
      render();
      active.focus();
    });
  });

  render();
  return render;
}

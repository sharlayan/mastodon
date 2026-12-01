import { debounce } from 'lodash';

const STORAGE_KEY = 'mastodon-emojipicker-size';
const SAVE_DEBOUNCE_MS = 500;

function validPickerSize(width, height) {
  const size = {};
  if (Number.isFinite(width) && width > 0) size.width = width;
  if (Number.isFinite(height) && height > 0) size.height = height;
  return size.width || size.height ? size : null;
}

export function loadEmojiPickerSize() {
  try {
    const saved = JSON.parse(localStorage.getItem(STORAGE_KEY));
    return validPickerSize(saved?.width, saved?.height);
  } catch {
    return null;
  }
}

export function computeEmojiPickerStyle(style, pickerSize) {
  if (!pickerSize) {
    return style;
  }

  return { ...style, ...pickerSize };
}

export function observeEmojiPickerSize(node) {
  if (!node) return undefined;

  let { width, height } = node.style;

  const save = debounce((size) => {
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify(size));
    } catch {}
  }, SAVE_DEBOUNCE_MS);

  const captureResize = () => {
    if (width === node.style.width && height === node.style.height) return;
    ({ width, height } = node.style);

    const size = validPickerSize(
      width.endsWith('px') ? parseFloat(width) : undefined,
      height.endsWith('px') ? parseFloat(height) : undefined,
    );
    if (size) save(size);
  };

  const observer = new MutationObserver(captureResize);
  observer.observe(node, { attributes: true, attributeFilter: ['style'] });

  return () => {
    observer.disconnect();
    captureResize();
    save.flush();
  };
}

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import {
  computeEmojiPickerStyle,
  loadEmojiPickerSize,
  observeEmojiPickerSize,
} from '../picker_size';

const STORAGE_KEY = 'mastodon-emojipicker-size';

describe('loadEmojiPickerSize', () => {
  beforeEach(() => {
    localStorage.clear();
  });

  it('parses a stored size and returns null when nothing or invalid JSON is stored', () => {
    expect(loadEmojiPickerSize()).toBeNull();

    localStorage.setItem(STORAGE_KEY, JSON.stringify({ width: 320, height: 400 }));

    expect(loadEmojiPickerSize()).toEqual({ width: 320, height: 400 });

    localStorage.setItem(STORAGE_KEY, '{not json');

    expect(loadEmojiPickerSize()).toBeNull();

    localStorage.setItem(STORAGE_KEY, JSON.stringify({ width: '100%', height: -1 }));
    expect(loadEmojiPickerSize()).toBeNull();

    localStorage.setItem(STORAGE_KEY, JSON.stringify({ width: 320, height: 0 }));
    expect(loadEmojiPickerSize()).toEqual({ width: 320 });
  });
});

describe('computeEmojiPickerStyle', () => {
  it('returns the base style without a size and merges width and height from a stored size', () => {
    const style = { color: 'red' };

    expect(computeEmojiPickerStyle(style, null)).toBe(style);

    const result = computeEmojiPickerStyle(
      { color: 'red' },
      { width: 320, height: 400 },
    );

    expect(result).toEqual({ color: 'red', width: 320, height: 400 });
    expect(computeEmojiPickerStyle({ height: 'auto' }, { width: 320 }))
      .toEqual({ height: 'auto', width: 320 });
  });
});

describe('observeEmojiPickerSize', () => {
  let node;

  beforeEach(() => {
    localStorage.clear();
    vi.useFakeTimers();
    node = document.createElement('div');
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it('preserves the requested size across layout, viewport and positioning changes', async () => {
    node.style.width = '520px';
    node.style.height = '460px';
    const stop = observeEmojiPickerSize(node);
    const write = vi.spyOn(Storage.prototype, 'setItem');
    try {
      node.style.boxSizing = 'border-box';
      node.style.padding = '4px';
      node.style.maxWidth = '300px';
      node.style.transform = 'translate(4px, 8px)';
      await vi.runAllTimersAsync();
      stop();
      expect(write).not.toHaveBeenCalled();
      expect(node.style.width).toBe('520px');
      expect(node.style.height).toBe('460px');
    } finally {
      write.mockRestore();
    }
  });

  it('saves the final drag size, including a change on just one axis', async () => {
    const stop = observeEmojiPickerSize(node);
    node.style.width = '380.5px';
    await vi.runAllTimersAsync();
    expect(loadEmojiPickerSize()).toEqual({ width: 380.5 });

    node.style.width = '410px';
    node.style.height = '320px';
    await Promise.resolve();
    node.style.width = '430px';
    await vi.runAllTimersAsync();
    expect(loadEmojiPickerSize()).toEqual({ width: 430, height: 320 });
    stop();
  });

  it('flushes the latest drag on immediate close and ignores subsequent changes', async () => {
    const stop = observeEmojiPickerSize(node);
    node.style.height = '410px';
    stop();
    expect(loadEmojiPickerSize()).toEqual({ height: 410 });

    node.style.height = '450px';
    await vi.runAllTimersAsync();
    expect(loadEmojiPickerSize()).toEqual({ height: 410 });
  });
});

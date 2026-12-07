import { IntlProvider } from 'react-intl';

import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';

import { EmojiTextInputField } from './emoji_text_field';

vi.mock('../emoji/picker', async () => {
  const { useCallback } = await import('react');
  const EmojiPickerButton = ({
    onPick,
  }: {
    onPick: (emoji: string) => void;
  }) => {
    const handleClick = useCallback(() => {
      onPick(':blobcat:');
    }, [onPick]);
    return (
      <button type='button' onClick={handleClick}>
        Pick
      </button>
    );
  };
  return { emojiToString: (emoji: string) => emoji, EmojiPickerButton };
});

function pick(value: string | undefined) {
  const onChange = vi.fn();
  render(
    <IntlProvider locale='en'>
      <EmojiTextInputField label='Name' value={value} onChange={onChange} />
    </IntlProvider>,
  );
  fireEvent.click(screen.getByText('Pick'));
  return onChange;
}

describe('EmojiTextInputField', () => {
  it.each([
    ['', ':blobcat: '],
    [undefined, ':blobcat: '],
    ['hi', 'hi :blobcat: '],
  ])('inserts a picked emoji into %j', (value, expected) => {
    expect(pick(value)).toHaveBeenCalledWith(expected);
  });
});

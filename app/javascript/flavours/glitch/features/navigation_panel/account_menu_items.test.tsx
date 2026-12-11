import { IntlProvider } from 'react-intl';

import { MemoryRouter } from 'react-router-dom';

import { cleanup, fireEvent, render, screen } from '@testing-library/react';

import { Menu } from '@/flavours/glitch/components/menu';

import { AccountMenuItems } from './account_menu_items';

const dispatch = vi.hoisted(() => vi.fn());
vi.hoisted(() => {
  window.matchMedia = vi.fn(() => ({
    matches: false,
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
  })) as unknown as typeof window.matchMedia;
});
vi.mock('@/flavours/glitch/store', async (importOriginal) => ({
  ...(await importOriginal()),
  useAppDispatch: () => dispatch,
}));
vi.mock('@/flavours/glitch/identity_context', () => ({
  useIdentity: () => ({ accountId: 'alice' }),
}));
vi.mock('@/flavours/glitch/hooks/useAccount', () => ({
  useAccount: () => ({ acct: 'alice' }),
}));
vi.mock('@/flavours/glitch/components/avatar', () => ({ Avatar: () => null }));
vi.mock('@/flavours/glitch/components/display_name', () => ({
  DisplayName: () => 'Alice',
}));
vi.mock('@/flavours/glitch/components/display_name/default', () => ({
  useAccountHandle: () => '@alice',
}));
vi.mock('@/flavours/glitch/sharlayan/registry/navigation/redesign', () => ({
  SharlayanRedesignAccountMenuItems: () => null,
}));
vi.mock('@/flavours/glitch/features/annual_report/nav_item', () => ({
  AnnualReportMenuItem: () => null,
}));

describe('account settings menu', () => {
  afterEach(cleanup);

  it.each(['default', 'mobile'] as const)(
    'opens app settings next to account preferences in the %s menu',
    (context) => {
      render(
        <MemoryRouter>
          <IntlProvider locale='en'>
            <Menu type='navigation'>
              <AccountMenuItems context={context} />
            </Menu>
          </IntlProvider>
        </MemoryRouter>,
      );
      const preferences = screen.getByRole('link', { name: 'Settings' });
      const appSettings = screen.getByRole('button', { name: 'App settings' });
      expect(
        preferences.compareDocumentPosition(appSettings) &
          Node.DOCUMENT_POSITION_FOLLOWING,
      ).toBeTruthy();
      fireEvent.click(appSettings);
      expect(dispatch).toHaveBeenLastCalledWith({
        type: 'MODAL_OPEN',
        payload: { modalType: 'SETTINGS', modalProps: {} },
      });
    },
  );
});

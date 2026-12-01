import { IntlProvider } from 'react-intl';
import { MemoryRouter } from 'react-router-dom';
import { Provider } from 'react-redux';

import { configureStore } from '@reduxjs/toolkit';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';

import { getLocale } from 'flavours/glitch/locales/global_locale';
import { loadLocale } from 'flavours/glitch/locales/load_locale';
import { rootReducer } from 'flavours/glitch/reducers';
import { SettingsModal } from 'flavours/glitch/features/ui/util/async-components';

vi.hoisted(() => {
  window.matchMedia = () => ({ matches: false, addEventListener: () => {}, removeEventListener: () => {} });
});

describe('glitch app settings', () => {
  afterEach(cleanup);

  it('loads the settings modal with Korean labels and editable local preferences', async () => {
    document.documentElement.lang = 'ko';
    await loadLocale();
    const { default: LocalSettings } = await SettingsModal();
    const store = configureStore({ reducer: rootReducer, middleware: getDefaultMiddleware => getDefaultMiddleware({ serializableCheck: false, immutableCheck: false }) });

    render(
      <Provider store={store}>
        <MemoryRouter>
          <IntlProvider {...getLocale()}>
            <LocalSettings />
          </IntlProvider>
        </MemoryRouter>
      </Provider>,
    );

    expect(screen.getByRole('heading', { name: '일반' })).toBeTruthy();
    const instanceInfo = screen.getByRole('checkbox', { name: /^게시물에 인스턴스 정보 표시/ });
    const previousValue = instanceInfo.checked;
    fireEvent.click(instanceInfo);
    expect(store.getState().getIn(['local_settings', 'show_instance_info'])).toBe(!previousValue);
  });
});

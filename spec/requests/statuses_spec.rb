# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Statuses' do
  describe 'GET /@:account_username/:id' do
    let(:account) { Fabricate(:account) }
    let(:status)  { Fabricate(:status, account: account) }

    context 'when a status is soft-hidden' do
      let(:owner) { Fabricate(:user, role: UserRole.find_by(name: 'Owner')) }

      around do |example|
        ClimateControl.modify(OC_ROLEPLAY_OPTION: 'true') { example.run }
      end

      before do
        Setting.soft_hide_deletion = true
        RpHiddenStatus.create!(status: status)
      end

      after do
        Setting.soft_hide_deletion = false
      end

      it 'renders the web status page for the signed-in owner' do
        sign_in owner

        get short_account_status_path(account_username: account.username, id: status.id)

        expect(response).to have_http_status(200)
      end

      it 'does not render the web status page for another user' do
        sign_in Fabricate(:user)

        get short_account_status_path(account_username: account.username, id: status.id)

        expect(response).to have_http_status(404)
      end
    end

    context 'when signed out' do
      context 'when account is permanently suspended' do
        before do
          account.suspend!
          account.deletion_request.destroy
        end

        it 'returns http gone' do
          get "/@#{account.username}/#{status.id}"

          expect(response)
            .to have_http_status(410)
        end
      end

      context 'when account is temporarily suspended' do
        before { account.suspend! }

        it 'returns http forbidden' do
          get "/@#{account.username}/#{status.id}"

          expect(response)
            .to have_http_status(403)
        end
      end

      context 'when account is permanently deleted' do
        before do
          account.mark_deleted!
          account.deletion_request.destroy
        end

        it 'returns http gone' do
          get "/@#{account.username}/#{status.id}"

          expect(response)
            .to have_http_status(410)
        end
      end

      context 'when account is temporarily deleted' do
        before do
          account.mark_deleted!
        end

        it 'returns http forbidden' do
          get "/@#{account.username}/#{status.id}"

          expect(response)
            .to have_http_status(403)
        end
      end

      context 'when status is a reblog' do
        let(:original_account) { Fabricate(:account, domain: 'example.com') }
        let(:original_status) { Fabricate(:status, account: original_account, url: 'https://example.com/123') }
        let(:status) { Fabricate(:status, account: account, reblog: original_status) }

        it 'redirects to the original status' do
          get "/@#{status.account.username}/#{status.id}"

          expect(response)
            .to redirect_to(original_status.url)
        end
      end

      context 'when status visibility is public' do
        subject { get short_account_status_path(account_username: account.username, id: status.id, format: format) }

        let(:status) { Fabricate(:status, account: account, visibility: :public) }

        context 'with HTML' do
          let(:format) { 'html' }

          it 'renders status successfully', :aggregate_failures do
            subject

            expect(response)
              .to have_http_status(200)
            expect(response.headers).to include(
              'Vary' => 'Accept, Accept-Language, Cookie',
              'Cache-Control' => include('public'),
              'Link' => include('activity+json')
            )
            expect(response.body)
              .to include(status.text)
          end

          context 'with a Drive video attachment' do
            let(:drive_file) { account.drive_files.create!(file: attachment_fixture('attachment.jpg')) }
            let!(:media) do
              drive_file.build_pointer(account).tap do |pointer|
                pointer.type = :video
                pointer.status = status
                pointer.save!
              end
            end

            it 'renders a player card with Drive resolver URLs', :aggregate_failures do
              subject

              expect(response).to have_http_status(200)
              expect(response.parsed_body)
                .to have_css("meta[property='og:image'][content='#{drive_media_url(media.drive_access_key, :small)}']", visible: :all)
                .and have_css("meta[property='og:video'][content='#{drive_media_url(media.drive_access_key, :original)}']", visible: :all)
                .and have_css("meta[property='twitter:card'][content='player']", visible: :all)
            end
          end
        end

        context 'with JSON' do
          let(:format) { 'json' }

          it 'renders ActivityPub Note object successfully', :aggregate_failures do
            subject

            expect(response)
              .to have_http_status(200)
              .and have_cacheable_headers.with_vary('Accept, Accept-Language, Cookie')

            expect(response.headers).to include(
              'Content-Type' => include('application/activity+json'),
              'Link' => include('activity+json')
            )
            expect(response.parsed_body)
              .to include(content: include(status.text))
          end
        end
      end

      context 'when status visibility is private' do
        let(:status) { Fabricate(:status, account: account, visibility: :private) }

        it 'returns http not found' do
          get short_account_status_path(account_username: account.username, id: status.id)

          expect(response)
            .to have_http_status(404)
        end
      end

      context 'when status visibility is direct' do
        let(:status) { Fabricate(:status, account: account, visibility: :direct) }

        it 'returns http not found' do
          get short_account_status_path(account_username: account.username, id: status.id)

          expect(response)
            .to have_http_status(404)
        end
      end
    end

    context 'when signed in' do
      subject { get short_account_status_path(account_username: account.username, id: status.id, format: format) }

      let(:user) { Fabricate(:user) }

      before { sign_in_with_session(user) }

      context 'when account blocks user' do
        before { account.block!(user.account) }

        it 'returns http not found' do
          get "/@#{status.account.username}/#{status.id}"

          expect(response)
            .to have_http_status(404)
        end
      end

      context 'when status is public' do
        context 'with HTML' do
          let(:format) { 'html' }

          it 'renders status successfully', :aggregate_failures do
            subject

            expect(response)
              .to have_http_status(200)
            expect(response.headers).to include(
              'Vary' => 'Accept, Accept-Language, Cookie',
              'Cache-Control' => include('private'),
              'Link' => include('activity+json')
            )
            expect(response.body)
              .to include(status.text)
          end
        end

        context 'with JSON' do
          let(:format) { 'json' }

          it 'renders ActivityPub Note object successfully', :aggregate_failures do
            subject

            expect(response)
              .to have_http_status(200)
            expect(response.headers).to include(
              'Vary' => 'Accept, Accept-Language, Cookie',
              'Cache-Control' => include('private'),
              'Content-Type' => include('application/activity+json'),
              'Link' => include('activity+json')
            )
            expect(response.parsed_body)
              .to include(content: include(status.text))
          end
        end

        context 'when local status page access is disabled' do
          let(:format) { 'html' }

          before { Setting.local_status_page_access = 'disabled' }

          it 'returns not found for a regular user' do
            subject

            expect(response).to have_http_status(404)
          end

          it 'allows a user with the view feeds permission' do
            user.update!(role: Fabricate(:user_role, permissions: UserRole::FLAGS[:view_feeds]))

            subject

            expect(response).to have_http_status(200)
          end
        end
      end

      context 'when status is private' do
        let(:status) { Fabricate(:status, account: account, visibility: :private) }

        context 'when user is authorized to see it' do
          before { user.account.follow!(account) }

          context 'with HTML' do
            let(:format) { 'html' }

            it 'renders status successfully', :aggregate_failures do
              subject

              expect(response)
                .to have_http_status(200)

              expect(response.headers).to include(
                'Vary' => 'Accept, Accept-Language, Cookie',
                'Cache-Control' => include('private'),
                'Link' => include('activity+json')
              )
              expect(response.body)
                .to include(status.text)
            end
          end

          context 'with JSON' do
            let(:format) { 'json' }

            it 'renders ActivityPub Note object successfully', :aggregate_failures do
              subject

              expect(response)
                .to have_http_status(200)
              expect(response.headers).to include(
                'Vary' => 'Accept, Accept-Language, Cookie',
                'Cache-Control' => include('private'),
                'Content-Type' => include('application/activity+json'),
                'Link' => include('activity+json')
              )
              expect(response.parsed_body)
                .to include(content: include(status.text))
            end
          end
        end

        context 'when user is not authorized to see it' do
          let(:format) { 'html' }

          it 'returns http not found' do
            subject

            expect(response)
              .to have_http_status(404)
          end
        end
      end

      context 'when status is direct' do
        let(:status) { Fabricate(:status, account: account, visibility: :direct) }

        context 'when user is authorized to see it' do
          before { Fabricate(:mention, account: user.account, status: status) }

          context 'with HTML' do
            let(:format) { 'html' }

            it 'renders status successfully', :aggregate_failures do
              subject

              expect(response)
                .to have_http_status(200)
              expect(response.headers).to include(
                'Vary' => 'Accept, Accept-Language, Cookie',
                'Cache-Control' => include('private'),
                'Link' => include('activity+json')
              )
              expect(response.body)
                .to include(status.text)
            end
          end

          context 'with JSON' do
            let(:format) { 'json' }

            it 'renders ActivityPub Note object successfully' do
              subject

              expect(response)
                .to have_http_status(200)
              expect(response.headers).to include(
                'Vary' => 'Accept, Accept-Language, Cookie',
                'Cache-Control' => include('private'),
                'Content-Type' => include('application/activity+json'),
                'Link' => include('activity+json')
              )
              expect(response.parsed_body)
                .to include(content: include(status.text))
            end
          end
        end

        context 'when user is not authorized to see it' do
          let(:format) { 'html' }

          it 'returns http not found' do
            subject

            expect(response)
              .to have_http_status(404)
          end
        end
      end

      private

      def sign_in_with_session(user)
        # The regular `sign_in` helper does not actually set session cookies
        # The endpoint responses here rely on cookie/session checks to set cache privacy headers
        # To enable that, perform a full sign in which will establish those cookies for subsequent spec requests
        post user_session_path, params: { user: { email: user.email, password: user.password } }
      end
    end

    context 'with "HTTP Signature" access signed by a remote account' do
      subject do
        get short_account_status_path(account_username: status.account.username, id: status.id, format: format),
            headers: nil,
            sign_with: remote_account
      end

      let(:format) { 'html' }
      let(:remote_account) { Fabricate(:account, domain: 'host.example') }

      context 'when account blocks the remote account' do
        before { account.block!(remote_account) }

        it 'returns http not found' do
          subject

          expect(response)
            .to have_http_status(404)
        end
      end

      context 'when account domain blocks the domain of the remote account' do
        before { account.block_domain!(remote_account.domain) }

        it 'returns http not found' do
          subject

          expect(response)
            .to have_http_status(404)
        end
      end

      context 'when status has public visibility' do
        context 'with HTML' do
          let(:format) { 'html' }

          it 'renders status successfully', :aggregate_failures do
            subject

            expect(response)
              .to have_http_status(200)
            expect(response.headers).to include(
              'Vary' => 'Accept, Accept-Language, Cookie',
              'Cache-Control' => include('private'),
              'Link' => include('activity+json')
            )
            expect(response.body)
              .to include(status.text)
          end
        end

        context 'with JSON' do
          let(:format) { 'json' }

          it 'renders ActivityPub Note object successfully', :aggregate_failures do
            subject

            expect(response)
              .to have_http_status(200)
              .and have_cacheable_headers.with_vary('Accept, Accept-Language, Cookie')
            expect(response.headers).to include(
              'Content-Type' => include('application/activity+json'),
              'Link' => include('activity+json')
            )
            expect(response.parsed_body)
              .to include(content: include(status.text))
          end
        end

        context 'with JSON and querying the new paths' do
          subject do
            get ap_account_status_path(account_id: status.account_id, id: status.id),
                headers: { 'Accept' => 'application/activity+json' },
                sign_with: remote_account
          end

          let(:format) { 'json' }

          it 'renders ActivityPub Note object successfully', :aggregate_failures do
            subject

            expect(response)
              .to have_http_status(200)
              .and have_cacheable_headers.with_vary('Accept, Accept-Language, Cookie')
            expect(response.headers).to include(
              'Content-Type' => include('application/activity+json'),
              'Link' => include('activity+json')
            )
            expect(response.parsed_body)
              .to include(content: include(status.text))
          end
        end
      end

      context 'when status has private visibility' do
        let(:status) { Fabricate(:status, account: account, visibility: :private) }

        context 'when user is authorized to see it' do
          before { remote_account.follow!(account) }

          context 'with HTML' do
            let(:format) { 'html' }

            it 'renders status successfully', :aggregate_failures do
              subject

              expect(response)
                .to have_http_status(200)
              expect(response.headers).to include(
                'Vary' => 'Accept, Accept-Language, Cookie',
                'Cache-Control' => include('private'),
                'Link' => include('activity+json')
              )
              expect(response.body)
                .to include(status.text)
            end
          end

          context 'with JSON' do
            let(:format) { 'json' }

            it 'renders ActivityPub Note object successfully' do
              subject

              expect(response)
                .to have_http_status(200)
              expect(response.headers).to include(
                'Vary' => 'Accept, Accept-Language, Cookie',
                'Cache-Control' => include('private'),
                'Content-Type' => include('application/activity+json'),
                'Link' => include('activity+json')
              )

              expect(response.parsed_body)
                .to include(content: include(status.text))
            end
          end
        end

        context 'when user is not authorized to see it' do
          it 'returns http not found' do
            subject

            expect(response)
              .to have_http_status(404)
          end
        end
      end

      context 'when status is direct' do
        let(:status) { Fabricate(:status, account: account, visibility: :direct) }

        context 'when user is authorized to see it' do
          before { Fabricate(:mention, account: remote_account, status: status) }

          context 'with HTML' do
            let(:format) { 'html' }

            it 'renders status successfully', :aggregate_failures do
              subject

              expect(response)
                .to have_http_status(200)
              expect(response.headers).to include(
                'Vary' => 'Accept, Accept-Language, Cookie',
                'Cache-Control' => include('private'),
                'Link' => include('activity+json')
              )
              expect(response.body)
                .to include(status.text)
            end
          end

          context 'with JSON' do
            let(:format) { 'json' }

            it 'renders ActivityPub Note object', :aggregate_failures do
              subject

              expect(response)
                .to have_http_status(200)
              expect(response.headers).to include(
                'Vary' => 'Accept, Accept-Language, Cookie',
                'Cache-Control' => include('private'),
                'Content-Type' => include('application/activity+json'),
                'Link' => include('activity+json')
              )
              expect(response.parsed_body)
                .to include(content: include(status.text))
            end
          end
        end

        context 'when user is not authorized to see it' do
          it 'returns http not found' do
            subject

            expect(response)
              .to have_http_status(404)
          end
        end
      end
    end
  end
end

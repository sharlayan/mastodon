import PropTypes from 'prop-types';

import { defineMessages, FormattedMessage } from 'react-intl';

import ImmutablePropTypes from 'react-immutable-proptypes';
import { ImmutablePureComponent } from 'react-immutable-pure-component';
import { connect } from 'react-redux';

import { debounce } from 'lodash';

import { injectIntl } from '@/flavours/glitch-classic/components/intl';
import BlockIcon from '@/material-icons/400-24px/block-fill.svg?react';
import { fetchBlocks, expandBlocks } from '@/flavours/glitch-classic/actions/blocks';
import { Account } from '@/flavours/glitch-classic/components/account';
import { Column } from '@/flavours/glitch-classic/components/column';
import { LoadingIndicator } from '@/flavours/glitch-classic/components/loading_indicator';
import ScrollableList from '@/flavours/glitch-classic/components/scrollable_list';
import { ColumnHeader as LegacyColumnHeader } from '@/flavours/glitch-classic/components/column/header';
import { isRedesignEnabled } from '@/flavours/glitch-classic/utils/environment';
import { ColumnHeader } from '@/flavours/glitch-classic/components/column_header';
import { Helmet } from '@unhead/react/helmet';

const messages = defineMessages({
  heading: { id: 'column.blocks', defaultMessage: 'Blocked users' },
  heading_redesign: { id: 'column.blocked_accounts', defaultMessage: 'Blocked Accounts' },
});

const mapStateToProps = state => ({
  accountIds: state.getIn(['user_lists', 'blocks', 'items']),
  hasMore: !!state.getIn(['user_lists', 'blocks', 'next']),
  isLoading: state.getIn(['user_lists', 'blocks', 'isLoading'], true),
});

class Blocks extends ImmutablePureComponent {

  static propTypes = {
    params: PropTypes.object.isRequired,
    dispatch: PropTypes.func.isRequired,
    accountIds: ImmutablePropTypes.list,
    hasMore: PropTypes.bool,
    isLoading: PropTypes.bool,
    intl: PropTypes.object.isRequired,
    multiColumn: PropTypes.bool,
  };

  componentDidMount () {
    this.props.dispatch(fetchBlocks());
  }

  handleLoadMore = debounce(() => {
    this.props.dispatch(expandBlocks());
  }, 300, { leading: true });

  render () {
    const { intl, accountIds, hasMore, multiColumn, isLoading } = this.props;

    if (!accountIds) {
      return (
        <Column>
          <LoadingIndicator />
        </Column>
      );
    }

    const emptyMessage = <FormattedMessage id='empty_column.blocks' defaultMessage="You haven't blocked any accounts yet." />;

    return (
      <Column bindToDocument={!multiColumn}>
        {isRedesignEnabled() ? (
          <ColumnHeader withBackButton={multiColumn && 'auto'} title={intl.formatMessage(messages.heading_redesign)} />
        ) : (
          <LegacyColumnHeader icon='ban' iconComponent={BlockIcon} title={intl.formatMessage(messages.heading)} showBackButton />
        )}
        <ScrollableList
          scrollKey='blocks'
          onLoadMore={this.handleLoadMore}
          hasMore={hasMore}
          isLoading={isLoading}
          emptyMessage={emptyMessage}
          bindToDocument={!multiColumn}
        >
          {accountIds.map(id =>
            <Account key={id} id={id} defaultAction='block' />,
          )}
        </ScrollableList>

        <Helmet>
          <title>
            {intl.formatMessage(isRedesignEnabled() ? messages.heading_redesign : messages.heading)}
          </title>
          <meta name='robots' content='noindex' />
        </Helmet>
      </Column>
    );
  }

}

export default connect(mapStateToProps)(injectIntl(Blocks));

import 'package:flutter/widgets.dart';

import '../i18n/strings.g.dart';
import '../services/catalog/catalog_source.dart';
import 'snackbar_helper.dart';

/// Says why a watchlist change did not happen. A title that is already on the
/// user's list was left alone on purpose, so that is not styled as an error.
void showWatchlistFailureSnackBar(BuildContext context, Object error) {
  if (error is AlreadyOnListException) {
    showAppSnackBar(context, t.explore.alreadyOnList);
  } else {
    showErrorSnackBar(context, t.explore.watchlistUpdateFailed);
  }
}

import 'package:mahakka/memo/api/graph_cash/models/graph_profile.dart';
import 'package:mahakka/memo/model/memo_model_creator.dart';

class GraphProfileToMemoModelCreator {
  const GraphProfileToMemoModelCreator();

  MemoModelCreator map(
      GraphProfile profile, {
        MemoModelCreator? existing,
      }) {
    final base = existing ?? MemoModelCreator(id: profile.address ?? '');

    final name = profile.name?.trim();
    if (name != null && name.isNotEmpty) {
      base.name = name;
    }

    final text = profile.profileText?.trim();
    if (text != null && text.isNotEmpty) {
      base.profileText = text;
    }

    final pic = profile.pic?.trim();
    if (pic != null && pic.isNotEmpty && pic != 'null') {
      base.profileImgurUrl = pic;
    }

    // NEW: persist unique link addresses so avatar probing can fall back to them.
    base.linkAddresses = profile.dedupedLinkAddresses;

    return base;
  }
}
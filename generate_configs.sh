# generate_config.sh

# Source the configuration file to load the variables
source config.sh

# -----------------
# Generate WHITELIST DOMAIN file
# -----------------
echo "// lib/config_whitelist.dart
// This file is auto-generated. Do not edit.

const whitelistPatterns = [
  WhitelistMediaDomains.imgur,
  WhitelistMediaDomains.giphy,
  WhitelistMediaDomains.domains,
  WhitelistMediaDomains.psfIpfs,
  WhitelistMediaDomains.odysee,
  WhitelistMediaDomains.youtube,
  WhitelistMediaDomains.github,
  WhitelistMediaDomains.gitlab,
  WhitelistMediaDomains.reddit,
  WhitelistMediaDomains.redditImages,
  WhitelistMediaDomains.twitter,
  WhitelistMediaDomains.twitterInternal,
  WhitelistMediaDomains.twitterImages,
  WhitelistMediaDomains.twitterVideos,
  WhitelistMediaDomains.telegram,
];

class WhitelistMediaDomains {
  static const String imgur = r'https?:\/\/(i\.imgur\.com\/)([a-zA-Z0-9]+)\.(jpe?g|png|gif|mp4|webp)';
  static const String giphy = r'https?:\/\/(?:i\.|media\d*\.)?giphy\.com\/.*?\.(?:gif|webp|jpg|jpeg|png)(?:\?.*)?';
  static const String domains = r'https?://(?:[a-zA-Z0-9-]+\.)*(?:read\.cash|mahakka\.com|therealbitcoin\.club|memo\.cash|bmap\.app|bitcoinmap\.cash|yayalla\.com|papunto\.com)(?::\d+)?/[^\s]*(?:\?[^\s]*)?';
  static const String psfIpfs = r'https?://free-bch\.fullstack\.cash/ipfs/view/([a-zA-Z0-9]{46,})(?:/.*)?';
  static const String odysee = r'https?://(?:www\.)?odysee\.com/@[^\s/]+:[^\s/]+/[^\s?]*(?::[^\s/?]+)?';
  static const String youtube = r'\bhttps?://(?:www\.|m\.)?(?:youtube\.com/(?:(?:watch\?v=|embed/|v/|shorts/|live/|playlist\?.*\bv=)|(?:user/|channel/|c/)[^/\s]+/?(?:\?[^\s]*)?)|youtu\.be/|youtube\.com/shorts/)([a-zA-Z0-9_-]{11})(?:[?&][^\s]*)?\b';
  static const String github = r'https?://(?:[a-zA-Z0-9-]+\.)*github(?:usercontent)?\.com/[^\s]*(?:\?[^\s]*)?';
  static const String gitlab = r'https?://(?:[a-zA-Z0-9-]+\.)*gitlab(?:\.com|\.io|\.net)?/[^\s]*(?:\?[^\s]*)?';
  static const String reddit = r'https?:\/\/(?:www\.|np\.)?reddit\.com\/r\/[a-zA-Z0-9_]+\/(?:comments|s)\/[a-zA-Z0-9_]+\/(?:\S+)?';
  static const String redditImages = r'https?:\/\/(?:i\.redd\.it|preview\.redd\.it|external-preview\.redd\.it)\/(?:\S+\.(?:jpg|png|gif|gifv|jpeg|webp)|[a-zA-Z0-9]+)(?:\?.*)?';
  static const String twitter = r'https?:\/\/(?:www\.)?(?:twitter\.com|x\.com)\/[a-zA-Z0-9_]+\/?(?:status\/\d+)?';
  static const String twitterInternal = r'https?:\/\/t\.co\/[a-zA-Z0-9]+';
  static const String twitterImages = r'https?:\/\/pbs\.twimg\.com\/[^\s]+';
  static const String twitterVideos = r'https?:\/\/video\.twimg\.com\/[^\s]+';
  static const String telegram = r'https?:\/\/(?:www\.)?(?:t\.me|telegram\.org|telegram\.me|telegram\.dog|telesco\.pe|web\.telegram\.org|api\.telegram\.org|core\.telegram\.org)\/?(?:[a-zA-Z0-9_-]+)?(?:\/\S+)?';
}" > lib/config_whitelist.dart

# -----------------
# Generate bad word file
# -----------------
echo "// lib/config_hide_on_feed_trigger.dart
// This file is auto-generated. Do not edit.

const hideOnFeedTrigger = [
  'skynet.ar.io'
];

" > lib/config_hide_on_feed_trigger.dart

# -----------------
# Generate IPFS file
# -----------------
echo "// lib/config_ipfs.dart
// This file is auto-generated. Do not edit.

class IpfsConfig {
  static const String metadataFile = '$IPFS_METADATA_FILE';
  static const String mappingFile = '$IPFS_MAPPING_FILE';
  static const String ghToken = '$IPFS_GH_TOKEN';
  static const String ghRepo = '$IPFS_GH_REPO';
  static const String preferredNode = '$IPFS_PREFERRED_NODE';
  static const String rewriteUrl = 'https://mahakka.com/ipfs/';
}" > lib/config_ipfs.dart

# -----------------
# Generate Firebase Dart file
# -----------------
echo "// lib/config.dart
// This file is auto-generated. Do not edit.

class FirestoreCollections {
  static const String prefix = '$PREFIX';
  static const String topic = '$PREFIX$TOPIC_COLLECTION';
  static const String user = '$PREFIX$USER_COLLECTION';
  static const String tag = '$PREFIX$TAG_COLLECTION';
  static const String creator = '$PREFIX$CREATOR_COLLECTION';
  static const String posts = '$PREFIX$POSTS_COLLECTION';
  static const String metadata = '$PREFIX$METADATA_COLLECTION';
}" > lib/config.dart

# -----------------
# Generate Firebase .env file for functions
# -----------------
mkdir -p functions
echo "# functions/.env.local
# This file is auto-generated. Do not edit.

POSTS_COLLECTION='$PREFIX$POSTS_COLLECTION'
METADATA_COLLECTION='$PREFIX$METADATA_COLLECTION'" > functions/.env.local

echo "Configuration files generated successfully!"
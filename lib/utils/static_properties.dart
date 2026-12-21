// ignore_for_file: constant_identifier_names

class EventKind {
  static const int METADATA = 0;

  static const int TEXT_NOTE = 1;

  static const int CONTACT_LIST = 3;

  static const int DIRECT_MESSAGE = 4;

  static const int EVENT_DELETION = 5;

  static const int REPOST = 6;

  static const int REACTION = 7;

  static const int BADGE_AWARD = 8;

  static const int SEALED_EVENT = 13;

  static const int PRIVATE_DIRECT_MESSAGE = 14;

  static const int GENERIC_REPOST = 16;

  static const int PICTURE = 20;

  static const int VIDEO_HORIZONTAL = 21;

  static const int VIDEO_VERTICAL = 22;

  static const int GIFT_WRAP = 1059;

  static const int FILE_METADATA = 1063;

  static const int REPORTING = 1984;

  static const int DVM_CONTENT_FEED = 5300;

  static const int DVM_SCHEDULE_MASTER_RESPONSE = 5900;

  static const int DVM_SCHEDULE_MASTER_REQUEST = 5901;

  static const int DVM_SCHEDULE_POST = 5905;

  static const int DVM_CONTENT_FEED_RESPONSE = 6300;

  static const int POLL = 6969;

  static const int CASHU_REDEEMING_QUOTE = 7374;

  static const int CASHU_TOKEN = 7375;

  static const int CASHU_SPENDING = 7376;

  static const int CASHU_NUTZAP = 9321;

  static const int ZAP_REQUEST = 9734;

  static const int ZAP = 9735;

  /// NIP-84 highlight event.
  static const int HIGHLIGHT = 9802;

  static const int MUTE_LIST = 10000;

  static const int PINNED_NOTES = 10001;

  static const int RELAY_LIST_METADATA = 10002;

  static const int SEARCH_RELAYS = 10007;

  static const int FAVORITE_RELAYS = 10012;

  static const int INTEREST_SET = 10015;

  static const int CASHU_NUTZAP_INFORMATION = 10019;

  static const int DM_RELAYS = 10050;

  static const int BLOSSOM_SET = 10063;

  static const int NWC_INFO = 13194;

  static const int RELAY_MEMBERSHIP_LIST = 13534;

  static const int CASHU_WALLET = 17375;

  static const int AUTHENTICATION = 22242;

  static const int PUSH_CONFIG = 22456;

  static const int NWC_REQUEST = 23194;

  static const int NWC_RESPONSE = 23195;

  static const int REMOTE_SIGNER = 24133;

  static const int BLOSSOM_HTTP_AUTH = 24242;

  static const int HTTP_AUTH = 27235;

  static const int RELAY_JOIN_REQUEST = 28934;

  static const int RELAY_INVITE_REQUEST = 28935;

  static const int RELAY_LEAVE_REQUEST = 28936;

  static const int RELAY_SET = 30002;

  static const int CATEGORIZED_BOOKMARK = 30003;

  static const int BADGE_DEFINITION = 30009;

  static const int CURATION_ARTICLES = 30004;

  static const int CURATION_VIDEOS = 30005;

  static const int LONG_FORM = 30023;

  static const int LONG_FORM_DRAFT = 30024;

  static const int SMART_WIDGET_ENH = 30033;

  static const int APP_CUSTOM = 30078;

  static const int CREATOR_PLANS = 30164;

  static const int RELAY_DISCOVERY = 30166;

  static const int RELAY_REVIEW = 31987;

  static const int LEGACY_VIDEO_HORIZONTAL = 34235;

  static const int LEGACY_VIDEO_VERTICAL = 34236;

  static const int VIDEO_VIEW = 34237;

  static const int ECASH_MINT_RECOMMENDATION = 38000;

  static const int ECASH_MINT_INFO = 38172;

  static const int ECASH_MINT_DISCOVERY = 38173;

  static const int APPLICATION_INFO = 31990;

  static const int STARTER_PACKS = 39089;

  static const int MEDIA_PACKS = 39092;
 
  static const int COMMENT = 1111;

  static const int CHAT_MESSAGE = 9;

  static const int THREAD = 11;

  static const int NIP88_POLL = 1068;

  static const int NIP88_POLL_RESPONSE = 1018;

  static const int CALENDAR_DATE_EVENT = 31922;

  static const int CALENDAR_TIME_EVENT = 31923;

  static const int CALENDAR_RSVP = 31925;

  static const int ZAP_GOAL = 9041;

  static const int GROUP_PUT_USER = 9000;

  static const int GROUP_REMOVE_USER = 9001;

  static const int GROUP_EDIT_METADATA = 9002;

  static const int GROUP_DELETE_EVENT = 9005;

  static const int GROUP_CREATE = 9007;

  static const int GROUP_DELETE = 9008;

  static const int GROUP_CREATE_INVITE = 9009;

  static const int GROUP_UPDATE_PINS = 9010;

  static const int GROUP_JOIN_REQUEST = 9021;

  static const int GROUP_LEAVE_REQUEST = 9022;

  static const int GROUP_METADATA = 39000;

  static const int GROUP_ADMINS = 39001;

  static const int GROUP_MEMBERS = 39002;

  static const int GROUP_ROLES = 39003;

  static const int GROUP_LIVE_PARTICIPANTS = 39004;

  static const int GROUP_PINS = 39005;

  static const int GROUPS_LIST = 10009;

  static const int POMEGRANATE_SHARD = 20444;

  static const int POMEGRANATE_REGISTRATION = 20445;

  static const int POMEGRANATE_SETUP = 16440;
}

class CacheEventKind {
  static const int EVENT_STATS = 10000100;
}

class PointsActions {
  static const NEW_ACCOUNT = 'new_account';

  static const USERNAME = 'username';

  static const BIO = 'bio';

  static const PROFILE_PICTURE = 'profile_picture';

  static const COVER = 'cover';

  static const NIP05 = 'nip05';

  static const LUDS = 'luds';

  static const RELAYS_SETUP = 'relays_setup';

  static const TOPICS_SETUP = 'topics_setup';

  static const FOLLOW_YAKI = 'follow_yaki';

  static const FLASHNEWS_DRAFT = 'flashnews_draft';

  static const FLASHNEWS_POST = 'flashnews_post';

  static const UN_WRITE = 'un_write';

  static const UN_RATE = 'un_rate';

  static const CURATION_POST = 'curation_post';

  static const ARTICLE_POST = 'article_post';

  static const ARTICLE_DRAFT = 'article_draft';

  static const VIDEO_POST = 'video_post';

  static const BOOKMARK = 'bookmark';

  static const ZAP1 = 'zap-1';

  static const ZAP20 = 'zap-20';

  static const ZAP60 = 'zap-60';

  static const ZAP100 = 'zap-100';

  static const DMS = 'dms-5';

  static const DMSYAKI = 'dms-10';

  static const reaction = 'reaction';

  static const COMMENT_POST = 'comment_post';
}

class Pastables {
  static const IMAGE_FORMAT_JPG = '.jpg';

  static const IMAGE_FORMAT_JPEG = '.jpeg';

  static const IMAGE_FORMAT_GIF = '.gif';

  static const IMAGE_FORMAT_PNG = '.png';

  static const IMAGE_FORMAT_WEBP = '.webp';

  static const NOSTR_SCHEME_NPROFILE = 'nprofile';

  static const NOSTR_SCHEME_NADDR = 'naddr';

  static const VIDEO_FORMAT_MP4 = '.mp4';
}

const yakihonneHexCore =
    '20986fb83e775d96d188ca5c9df10ce6d613e0eb7e5768a0f0b12b37cdac21b3';

const FN_SEARCH_VALUE_CORE = 'FLASH NEWS';

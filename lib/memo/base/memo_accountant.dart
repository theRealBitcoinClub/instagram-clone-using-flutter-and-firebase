import 'dart:async';
import 'dart:io';
import 'package:mahakka/memo/api/graph_cash/post_popularity_fetcher.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mahakka/memo/base/memo_code.dart';
import 'package:mahakka/memo/base/memo_publisher.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';
import 'package:mahakka/memo/model/memo_model_user.dart';
import 'package:mahakka/memo/model/memo_tip.dart';
import 'package:mahakka/provider/popularity_score_cache.dart';

import '../../ipfs/ipfs_pin_claim_service.dart';
import '../../provider/electrum_provider.dart';
import '../../provider/user_provider.dart';
import '../../screens/add/add_post_providers.dart';
import 'memo_bitcoin_base.dart';

enum MemoAccountType { tokens, bch, memo }

enum MemoAccountantResponse {
  yes("Successfully published!"),
  noUtxo("Zero balance in wallet!"),
  lowBalance("Insufficient balance in wallet!"),
  dust("Transaction error, please report to @mahakka_com TG support."),
  connectionError("Network connection error!"),
  insufficientBalanceForIpfs("Insufficient balance in wallet for IPFS operation!");

  const MemoAccountantResponse(this.message);
  final String message;

  static String messageFromName(String name) {
    final cleanName = name.replaceAll('MemoAccountantResponse.', '');
    return MemoAccountantResponse.values.byName(cleanName).message;
  }
}

// Request types for the queue
enum MemoRequestType {
  publishReplyTopic,
  publishLike,
  publishReplyHashtags,
  publishImgurOrYoutube,
  profileSetAvatar,
  profileSetName,
  profileSetText,
  pinIpfsFile,
}

// Request class to hold all necessary data
class MemoRequest {
  final MemoRequestType type;
  final Completer<MemoPublishResult> completer;
  final Map<String, dynamic> data;

  MemoRequest({required this.type, required this.completer, required this.data});
}

// Provider for MemoAccountant
final memoAccountantProvider = Provider<MemoAccountant>((ref) {
  final user = ref.watch(userProvider);
  if (user == null) {
    throw Exception('User data not available for MemoAccountant.');
  }
  return MemoAccountant(ref, user);
});

class MemoAccountant {
  final MemoModelUser user;
  final Ref ref;

  // Request queue and processing state
  final List<MemoRequest> _requestQueue = [];
  bool _isProcessing = false;
  StreamController<MemoRequest>? _queueController;
  StreamSubscription<MemoRequest>? _queueSubscription;

  MemoAccountant(this.ref, this.user) {
    _initializeQueueProcessor();
  }

  void _initializeQueueProcessor() {
    _queueController = StreamController<MemoRequest>.broadcast();
    _queueSubscription = _queueController!.stream.listen(
      _processRequest,
      onError: (error) {
        print('MemoAccountant: Queue processor error: $error');
        _isProcessing = false;
        _processNextRequest();
      },
    );
  }

  // Add request to queue and return a future that completes when processed
  Future<MemoPublishResult> _enqueueRequest(MemoRequestType type, {Map<String, dynamic> data = const {}}) {
    final completer = Completer<MemoPublishResult>();
    final request = MemoRequest(type: type, completer: completer, data: data);

    _requestQueue.add(request);
    _processNextRequest();

    return completer.future;
  }

  void _processNextRequest() {
    if (_isProcessing || _requestQueue.isEmpty || _queueController == null) return;

    _isProcessing = true;
    final nextRequest = _requestQueue.removeAt(0);
    _queueController!.add(nextRequest);
  }

  Future<void> _processRequest(MemoRequest request) async {
    try {
      MemoPublishResult result;

      switch (request.type) {
        case MemoRequestType.publishReplyTopic:
          result = await _executePublishReplyTopic(request.data['post'] as MemoModelPost, request.data['postReply'] as String);
          break;

        case MemoRequestType.publishLike:
          result = await _executePublishLike(request.data['post'] as MemoModelPost);
          break;

        case MemoRequestType.publishReplyHashtags:
          result = await _executePublishReplyHashtags(request.data['post'] as MemoModelPost, request.data['text'] as String);
          break;

        case MemoRequestType.publishImgurOrYoutube:
          result = await _executePublishImgurOrYoutube(request.data['topic'] as String?, request.data['text'] as String);
          break;

        case MemoRequestType.profileSetAvatar:
          result = await _executeProfileSetAvatar(request.data['imgur'] as String);
          break;

        case MemoRequestType.profileSetName:
          result = await _executeProfileSetName(request.data['name'] as String);
          break;

        case MemoRequestType.profileSetText:
          result = await _executeProfileSetText(request.data['text'] as String);
          break;

        case MemoRequestType.pinIpfsFile:
          result = await _executePinIpfsFile(request.data['file'] as File, request.data['cid'] as String);
          break;
      }

      request.completer.complete(result);
    } catch (error) {
      print('MemoAccountant: Error processing request ${request.type}: $error');
      request.completer.complete(const MemoPublishResult(MemoAccountantResponse.connectionError));
    } finally {
      _isProcessing = false;
      _processNextRequest();
    }
  }

  // Public methods that now enqueue requests
  Future<MemoPublishResult> publishReplyTopic(MemoModelPost post) {
    return _enqueueRequest(MemoRequestType.publishReplyTopic, data: {'post': post, 'postReply': post.text});
  }

  Future<MemoPublishResult> publishLike(MemoModelPost post) {
    return _enqueueRequest(MemoRequestType.publishLike, data: {'post': post});
  }

  Future<MemoPublishResult> publishReplyHashtags(MemoModelPost post) {
    return _enqueueRequest(MemoRequestType.publishReplyHashtags, data: {'post': post, 'text': post.text});
  }

  Future<MemoPublishResult> publishImgurOrYoutube(String? topic, String text) {
    return _enqueueRequest(MemoRequestType.publishImgurOrYoutube, data: {'topic': topic, 'text': text});
  }

  Future<MemoPublishResult> profileSetAvatar(String imgur) {
    return _enqueueRequest(MemoRequestType.profileSetAvatar, data: {'imgur': imgur});
  }

  Future<MemoPublishResult> profileSetName(String name) {
    return _enqueueRequest(MemoRequestType.profileSetName, data: {'name': name});
  }

  Future<MemoPublishResult> profileSetText(String text) {
    return _enqueueRequest(MemoRequestType.profileSetText, data: {'text': text});
  }

  Future<MemoPublishResult> pinIpfsFile(File file, String cid) {
    return _enqueueRequest(MemoRequestType.pinIpfsFile, data: {'file': file, 'cid': cid});
  }

  // Balance checking method
  Future<bool> checkBalanceForIpfsOperation(double bchCost) async {
    try {
      print('MemoAccountant: Checking balance for IPFS operation with cost: $bchCost BCH');

      final bitcoinBase = await ref.read(electrumServiceProvider.future);
      final balance = await bitcoinBase.getBalances(user.legacyAddressMemoBch);

      // Convert BCH cost to satoshis
      final requiredSatoshis = (bchCost * 100000000).round();
      final requiredWithTolerance = (requiredSatoshis + MemoPublisher.feeMaxEstimation.toInt()).round();

      print('MemoAccountant: Current balance: ${balance.bch} sats, Required: ~$requiredWithTolerance sats (dependant on utxo set)');

      return balance.bch > requiredWithTolerance;
    } catch (e) {
      print('MemoAccountant: Error checking balance: $e');
      return false;
    }
  }

  // Actual execution methods
  Future<MemoPublishResult> _executePublishReplyTopic(MemoModelPost post, String postReply) async {
    MemoPublishResult result = await _tryPublishReplyTopic(user.wifLegacy, post, postReply);
    return _memoAccountantResponse(result);
  }

  Future<MemoPublishResult> _executePublishLike(MemoModelPost post) async {
    // Fetch the latest server-side state of the post from Graph.cash before
    // updating the local cache, so the new score is
    //   (server popularityScore + creator's share of this tip)
    // rather than (possibly stale local score + creator's share of this tip).
    //
    // `popularityScore` is the *total satoshi amount* of tips received, not
    // a like count. It can be any non-negative integer, not just +1.
    final MemoModelPost? scrapedPost = await _fetchLatestPost(post.id!);
    final MemoPublishResult result = await _tryPublishLike(post, user.wifLegacy);

    if (result.response == MemoAccountantResponse.yes) {
      ref.read(popularityScoreCacheProvider).updatePopularityScore(
        post.id!,
        tipAmount: user.tipAmount,
        scrapedPost: scrapedPost,
      );
    }

    return _memoAccountantResponse(result);
  }

  /// Fetch the latest post state from Graph.cash.
  ///
  /// Returns null on any failure — the caller falls back to
  /// `post.popularityScore` (same as the old scraper path when scraping
  /// failed). On success, `popularityScore` is set to the sum of all
  /// `Like.tip` amounts on the post, which is exactly what the old HTML
  /// scraper read from the `.tip-button` text on memo.cash.
  Future<MemoModelPost?> _fetchLatestPost(String postId) async {
    final MemoModelPost? post = await const PostPopularityFetcher().fetch(postId);
    return post;
  }

  Future<MemoPublishResult> _executePublishReplyHashtags(MemoModelPost post, String text) async {
    return _publishToMemo(
      MemoCode.profileMessage,
      text,
      tips: parseTips(creatorId: post.creatorId.isNotEmpty ? post.creatorId : post.creator!.id),
    );
  }

  Future<MemoPublishResult> _executePublishImgurOrYoutube(String? topic, String text) async {
    if (topic != null) {
      return _publishToMemo(MemoCode.topicMessage, text, top: topic, tips: parseTips());
    } else {
      return _publishToMemo(MemoCode.profileMessage, text, tips: parseTips());
    }
  }

  Future<MemoPublishResult> _executeProfileSetAvatar(String imgur) async {
    return _publishToMemo(MemoCode.profileImgUrl, imgur, tips: []);
  }

  Future<MemoPublishResult> _executeProfileSetName(String name) async {
    return _publishToMemo(MemoCode.profileName, name, tips: []);
  }

  Future<MemoPublishResult> _executeProfileSetText(String text) async {
    return _publishToMemo(MemoCode.profileText, text, tips: []);
  }

  Future<MemoPublishResult> _executePinIpfsFile(File file, String cid) async {
    try {
      print('MemoAccountant: Starting IPFS pin operation for CID: $cid');

      // Check balance before proceeding
      final bitcoinBase = await ref.read(electrumServiceProvider.future);
      final ipfsService = IpfsPinClaimService(bitcoinBase: bitcoinBase, serverUrl: 'https://file-stage.fullstack.cash');

      final bchCost = await ipfsService.fetchBCHWritePrice(file);
      final hasSufficientBalance = await checkBalanceForIpfsOperation(bchCost);

      if (!hasSufficientBalance) {
        return const MemoPublishResult(MemoAccountantResponse.insufficientBalanceForIpfs);
      }

      // Get current user for mnemonic
      final currentUser = ref.read(userProvider);
      if (currentUser == null) {
        print('MemoAccountant: No user found');
        return const MemoPublishResult(MemoAccountantResponse.connectionError);
      }

      // Proceed with pinning and verify the result
      final result = await ipfsService.pinClaimBCH(file, cid, mnemonic: currentUser.mnemonic, wif: currentUser.wifLegacy);

      // Verify the pinClaimBCH result
      final verificationResult = _verifyPinClaimResult(result, cid);
      if (verificationResult != MemoAccountantResponse.yes) {
        return MemoPublishResult(verificationResult);
      }

      // Update user with the new IPFS URL
      final resultMessage = await ref.read(userNotifierProvider.notifier).addIpfsUrlAndUpdate(cid);

      if (resultMessage != "success") {
        print('MemoAccountant: Failed to update user with CID: $resultMessage');
        return const MemoPublishResult(MemoAccountantResponse.connectionError);
      }

      ref.read(ipfsCidProvider.notifier).state = cid;
      print('MemoAccountant: IPFS pin successful, CID added to user: $cid');
      return const MemoPublishResult(MemoAccountantResponse.yes);
    } catch (e) {
      print('MemoAccountant: Error in IPFS pin operation: $e');
      return const MemoPublishResult(MemoAccountantResponse.connectionError);
    }
  }

  // Helper method to verify the pinClaimBCH result
  MemoAccountantResponse _verifyPinClaimResult(Map<String, String> result, String expectedCid) {
    try {
      // Check if result contains required fields
      if (result.isEmpty) {
        print('MemoAccountant: Empty result from pinClaimBCH');
        return MemoAccountantResponse.connectionError;
      }

      // Verify required transaction IDs are present
      final pobTxid = result['pobTxid'];
      final claimTxid = result['claimTxid'];

      if (pobTxid == null || pobTxid.isEmpty) {
        print('MemoAccountant: Missing or empty pobTxid in result');
        return MemoAccountantResponse.connectionError;
      }

      if (claimTxid == null || claimTxid.isEmpty) {
        print('MemoAccountant: Missing or empty claimTxid in result');
        return MemoAccountantResponse.connectionError;
      }

      // Verify transaction IDs are valid Bitcoin transaction hashes
      if (!_isValidBitcoinTxId(pobTxid)) {
        print('MemoAccountant: Invalid pobTxid format: $pobTxid');
        return MemoAccountantResponse.connectionError;
      }

      if (!_isValidBitcoinTxId(claimTxid)) {
        print('MemoAccountant: Invalid claimTxid format: $claimTxid');
        return MemoAccountantResponse.connectionError;
      }

      print('MemoAccountant: Pin claim verified successfully - pobTxid: $pobTxid, claimTxid: $claimTxid');
      return MemoAccountantResponse.yes;
    } catch (e) {
      print('MemoAccountant: Error verifying pin claim result: $e');
      return MemoAccountantResponse.connectionError;
    }
  }

  // Helper method to validate Bitcoin transaction ID format
  bool _isValidBitcoinTxId(String txid) {
    // Bitcoin transaction IDs are 64 character hexadecimal strings
    final regex = RegExp(r'^[a-fA-F0-9]{64}$');
    return regex.hasMatch(txid);
  }

  // Original helper methods (unchanged signatures, updated return types)
  Future<MemoPublishResult> _tryPublishLike(MemoModelPost post, String wif) async {
    var mp = await MemoPublisher.create(ref, MemoBitcoinBase.reOrderTxHash(post.id!), MemoCode.postLike, wif);
    List<MemoTip> tips = parseTips(creatorId: post.creatorId.isNotEmpty ? post.creatorId : post.creator!.id);
    return mp.doPublish(tips: tips);
  }

  MemoPublishResult _memoAccountantResponse(MemoPublishResult result) =>
      result.response != MemoAccountantResponse.yes
          ? MemoPublishResult(MemoAccountantResponse.lowBalance)
          : result;

  Future<MemoPublishResult> _tryPublishReplyTopic(String wif, MemoModelPost post, String postReply) async {
    List<MemoTip> tips = parseTips(creatorId: post.creatorId.isNotEmpty ? post.creatorId : post.creator!.id);
    return _publishToMemo(MemoCode.topicMessage, postReply, tips: tips, top: post.topicId);
  }

  Future<MemoPublishResult> _publishToMemo(MemoCode c, String text, {String? top, required List<MemoTip> tips}) async {
    MemoPublisher mp = await MemoPublisher.create(ref, text, c, user.wifLegacy);
    return mp.doPublish(topic: top ?? "", tips: tips);
  }

  List<MemoTip> parseTips({String? creatorId, TipAmount? tipTotalAmountArg, TipReceiver? receiverArg}) {
    var user = ref.read(userProvider)!;
    TipReceiver receiver = receiverArg ?? user.temporaryTipReceiver ?? user.tipReceiver;
    TipAmount tipAmount = tipTotalAmountArg ?? user.temporaryTipAmount ?? user.tipAmountEnum;
    int tipTotalAmount = tipAmount.value;

    if (tipTotalAmount == 0) return [];

    if (creatorId == null) return [MemoTip(MemoBitcoinBase.bchBurnerAddress, tipTotalAmount)];

    // Use the enum's built-in percentage calculation
    final (burnAmount, creatorAmount) = receiver.calculateAmounts(tipTotalAmount);

    List<MemoTip> tips = [];
    if (burnAmount != 0) {
      tips.add(MemoTip(MemoBitcoinBase.bchBurnerAddress, burnAmount));
    }
    if (creatorAmount != 0) {
      tips.add(MemoTip(creatorId, creatorAmount));
    }

    return tips;
  }

  // Cleanup method to dispose resources
  void dispose() {
    _queueSubscription?.cancel();
    _queueController?.close();
    _requestQueue.clear();
  }

  // Optional: Get queue status for UI feedback
  int get queueLength => _requestQueue.length;
  bool get isProcessing => _isProcessing;
  bool get hasPendingRequests => _requestQueue.isNotEmpty || _isProcessing;
}
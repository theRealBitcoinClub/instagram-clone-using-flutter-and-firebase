class GraphTxInput {
  const GraphTxInput({this.hash, this.index});
  final String? hash;
  final int? index;

  factory GraphTxInput.fromJson(Map<String, dynamic> json) => GraphTxInput(
        hash: json['hash'] as String?,
        index: (json['index'] as num?)?.toInt(),
      );

  static String get queryFields => 'hash index';
}

class GraphTxOutput {
  const GraphTxOutput({this.amount, this.address});
  final int? amount;
  final String? address;

  factory GraphTxOutput.fromJson(Map<String, dynamic> json) => GraphTxOutput(
        amount: (json['amount'] as num?)?.toInt(),
        address: (json['lock'] as Map<String, dynamic>?)?['address'] as String?,
      );

  static String get queryFields => 'amount lock { address }';
}

class GraphTxBlock {
  const GraphTxBlock({this.hash, this.height, this.timestamp});
  final String? hash;
  final int? height;
  final DateTime? timestamp;

  factory GraphTxBlock.fromJson(Map<String, dynamic> json) => GraphTxBlock(
        hash: json['hash'] as String?,
        height: (json['height'] as num?)?.toInt(),
        timestamp: json['timestamp'] != null
            ? DateTime.tryParse(json['timestamp'] as String)
            : null,
      );

  static String get queryFields => 'hash height timestamp';
}

class GraphTx {
  const GraphTx({
    this.hash,
    this.raw,
    this.inputs,
    this.outputs,
    this.blocks,
    this.seen,
    this.version,
    this.locktime,
  });

  final String? hash;
  final String? raw;
  final List<GraphTxInput>? inputs;
  final List<GraphTxOutput>? outputs;
  final List<GraphTxBlock>? blocks;
  final DateTime? seen;
  final int? version;
  final int? locktime;

  factory GraphTx.fromJson(Map<String, dynamic> json) => GraphTx(
        hash: json['hash'] as String?,
        raw: json['raw'] as String?,
        inputs: (json['inputs'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .map(GraphTxInput.fromJson)
            .toList(),
        outputs: (json['outputs'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .map(GraphTxOutput.fromJson)
            .toList(),
        blocks: (json['blocks'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .map(GraphTxBlock.fromJson)
            .toList(),
        seen: json['seen'] != null
            ? DateTime.tryParse(json['seen'] as String)
            : null,
        version: (json['version'] as num?)?.toInt(),
        locktime: (json['locktime'] as num?)?.toInt(),
      );

  static String get queryFields => '''
    hash
    raw
    inputs { ${GraphTxInput.queryFields} }
    outputs { ${GraphTxOutput.queryFields} }
    blocks { ${GraphTxBlock.queryFields} }
    seen
    version
    locktime
  ''';
}

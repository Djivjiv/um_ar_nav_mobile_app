import '../../core/utils/json_utils.dart';

class IndoorEdgeModel {
  final String id;
  final String fromNode;
  final String toNode;
  final String? floorPlanId;
  final double weight;
  final bool isTwoWay;
  final bool isActive;

  /// The measured real length in metres (`real_length_m`), set in the admin
  /// app. Null when not measured — including rows cached before the column
  /// existed — and then the length comes from the node pixel positions.
  final double? realLengthM;

  const IndoorEdgeModel({
    required this.id,
    required this.fromNode,
    required this.toNode,
    this.floorPlanId,
    this.weight = 1,
    this.isTwoWay = true,
    this.isActive = true,
    this.realLengthM,
  });

  /// Whether this edge joins [a] and [b], in either direction.
  bool joins(String a, String b) =>
      (fromNode == a && toNode == b) || (fromNode == b && toNode == a);

  /// The database only allows positive lengths; anything else is unset.
  static double? _positive(double? v) =>
      v != null && v.isFinite && v > 0 ? v : null;

  factory IndoorEdgeModel.fromMap(Map<String, dynamic> m) {
    return IndoorEdgeModel(
      id: J.strOr(m['id']),
      fromNode: J.strOr(m['from_node']),
      toNode: J.strOr(m['to_node']),
      floorPlanId: J.str(m['floor_plan_id']),
      weight: J.dblOr(m['weight'], 1),
      isTwoWay: J.boolOr(m['is_two_way'], true),
      isActive: J.boolOr(m['is_active'], true),
      realLengthM: _positive(J.dbl(m['real_length_m'])),
    );
  }
}

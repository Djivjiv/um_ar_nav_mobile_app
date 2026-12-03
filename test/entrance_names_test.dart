import 'package:flutter_test/flutter_test.dart';
import 'package:um_ar_mobile_app/core/utils/indoor_entrance.dart';
import 'package:um_ar_mobile_app/data/models/floor_plan_model.dart';
import 'package:um_ar_mobile_app/data/models/indoor_node_model.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_node_model.dart';
import 'package:um_ar_mobile_app/domain/services/unity_ar_route.dart';

/// Entrance names in the "Choose my entrance" lists: the indoor node's name
/// first when set, so entrances that share an entrance label differ.
const int b = 9;
const plan = FloorPlanModel(id: 90, buildingId: b, floorNumber: 1);

IndoorNodeModel door(String id, {String? name}) => IndoorNodeModel(
    id: id,
    buildingId: b,
    x: 0,
    y: 0,
    name: name,
    label: 'entrance',
    entranceLabel: 'Entrance',
    isEntrance: true);

OutdoorNodeModel out(String id, String indoor, {String? name}) =>
    OutdoorNodeModel(
        id: 'o$id',
        lat: 7.06,
        lng: 125.59,
        name: name,
        buildingId: b,
        isEntrance: true,
        entranceLabel: 'Entrance',
        indoorNodeId: indoor);

List<String> names(List<FloorNodes> floors, List<OutdoorNodeModel> outdoor) => [
      for (final e
          in buildingEntrances(buildingId: b, outdoorNodes: outdoor, floors: floors))
        e.name,
    ];

void main() {
  test('four entrances with the same entrance label: their node names', () {
    final nodes = [
      door('n1', name: 'First Entrance'),
      door('n2', name: 'Second Entrance'),
      door('n3', name: 'Third Entrance'),
      door('n4', name: 'Fourth Entrance'),
    ];
    final outdoor = [for (final n in nodes) out(n.id, n.id, name: 'Gate')];
    final list = names([(plan: plan, nodes: nodes)], outdoor);
    expect(list, [
      'First Entrance',
      'Second Entrance',
      'Third Entrance',
      'Fourth Entrance',
    ]);
  });

  test('no node name: the old order (entrance label, then outdoor name)', () {
    final nodes = [door('n1'), door('n2', name: '  ')];
    final outdoor = [out('n1', 'n1'), out('n2', 'n2')];
    expect(names([(plan: plan, nodes: nodes)], outdoor), ['Entrance', 'Entrance']);

    final unlabeled = OutdoorNodeModel(
        id: 'o3',
        lat: 7.06,
        lng: 125.59,
        name: 'Side Gate',
        buildingId: b,
        isEntrance: true,
        indoorNodeId: 'n3');
    const bare =
        IndoorNodeModel(id: 'n3', buildingId: b, x: 0, y: 0, label: 'entrance');
    expect(names([(plan: plan, nodes: [bare])], [unlabeled]), ['Side Gate']);
  });

  test('the AR entrance list (linkedEntrances) uses the same names', () {
    final nodes = [
      door('n1', name: 'First Entrance'),
      door('n2', name: 'Second Entrance'),
    ];
    final data = IndoorBuildingData(
      floors: [(plan: plan, nodes: nodes)],
      edgesByPlanId: const {},
      outdoorNodes: [for (final n in nodes) out(n.id, n.id)],
    );
    expect([for (final e in linkedEntrances(data, b)) e.name],
        ['First Entrance', 'Second Entrance']);
  });
}

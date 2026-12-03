import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/utils/indoor_entrance.dart';
import '../../../data/models/indoor_edge_model.dart';
import '../../../data/repositories/floor_plan_repository.dart';
import '../../../data/repositories/indoor_navigation_repository.dart';
import '../../../data/repositories/repository_exception.dart';
import '../../../domain/models/stairs_catalog.dart';
import '../../../domain/services/unity_ar_route.dart';
import '../../bloc/navigation/outdoor_nav_cubit.dart';

/// Loads one building's indoor map for indoor AR.
typedef IndoorLoader = Future<IndoorBuildingData> Function(int buildingId);

/// A building's floors, indoor nodes and edges from the repositories, plus
/// the campus outdoor nodes (entrances are paired with them). Used for the
/// entrance list and the entrance QR check.
Future<IndoorBuildingData> loadIndoorBuildingData(
    BuildContext context, int buildingId) async {
  final floorRepo = context.read<FloorPlanRepository>();
  final indoorRepo = context.read<IndoorNavigationRepository>();
  final nav = context.read<OutdoorNavCubit>();
  final plans = await floorRepo.getFloorsForBuilding(buildingId);
  if (!await nav.ensureGraph()) {
    throw RepositoryException(
        nav.state.error ?? IndoorNavigationRepository.connectionErrorMessage);
  }
  final floors = <FloorNodes>[];
  final edges = <int, List<IndoorEdgeModel>>{};
  for (final plan in plans) {
    final id = plan.id.toString();
    floors.add((plan: plan, nodes: await indoorRepo.getNodesForFloor(id)));
    edges[plan.id] = await indoorRepo.getEdgesForFloor(id);
  }
  return IndoorBuildingData(
    floors: floors,
    edgesByPlanId: edges,
    outdoorNodes: nav.repo.nodes,
    stairs: await loadStairsCatalog(),
  );
}

/// The bundled staircase files, read once per app run.
const List<String> stairsAssets = ['assets/stairs/be_stairs.json'];

Future<StairsCatalog>? _stairsCatalog;

/// [stairsAssets] parsed into one [StairsCatalog]. A missing or bad file is
/// left out (the route then uses Unity's plain stairs), never an error.
Future<StairsCatalog> loadStairsCatalog() =>
    _stairsCatalog ??= () async {
      final texts = <String>[];
      for (final path in stairsAssets) {
        try {
          texts.add(await rootBundle.loadString(path));
        } catch (e) {
          debugPrint('Stairs: could not load $path ($e)');
        }
      }
      final catalog = StairsCatalog.parse(texts);
      debugPrint('Stairs: ${catalog.byUpNodeId.length} staircase(s) loaded');
      return catalog;
    }();

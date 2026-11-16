part of 'search_cubit.dart';

enum SearchStatus { initial, loading, loaded, error }

/// A facility search result with the building it is in.
class FacilityHit {
  final FacilityModel facility;
  final String? buildingName;

  /// [accessRestriction] wording ("Staff only"), or null when open to all.
  final String? access;

  const FacilityHit(this.facility, {this.buildingName, this.access});
}

class SearchState {
  final SearchStatus status;
  final String query;
  final List<BuildingModel> buildings;
  final List<RoomModel> rooms;
  final List<FacilityHit> facilities;
  final List<IndoorNodeModel> indoorNodes;

  /// A result the user tapped from the search overlay, for the map to pin.
  /// Consumed (cleared) by the map once handled.
  final Map<String, dynamic>? pickedPlace;

  /// A warning to show above the results (e.g. closed places couldn't be
  /// checked), or null.
  final String? notice;

  const SearchState({
    required this.status,
    this.query = '',
    this.buildings = const [],
    this.rooms = const [],
    this.facilities = const [],
    this.indoorNodes = const [],
    this.pickedPlace,
    this.notice,
  });

  const SearchState.initial() : this(status: SearchStatus.initial);

  bool get isEmpty =>
      buildings.isEmpty &&
      rooms.isEmpty &&
      facilities.isEmpty &&
      indoorNodes.isEmpty;

  SearchState copyWith({
    SearchStatus? status,
    String? query,
    List<BuildingModel>? buildings,
    List<RoomModel>? rooms,
    List<FacilityHit>? facilities,
    List<IndoorNodeModel>? indoorNodes,
    Map<String, dynamic>? pickedPlace,
    bool clearPickedPlace = false,
    // Not carried over: a notice belongs to one set of results.
    String? notice,
  }) {
    return SearchState(
      status: status ?? this.status,
      query: query ?? this.query,
      buildings: buildings ?? this.buildings,
      rooms: rooms ?? this.rooms,
      facilities: facilities ?? this.facilities,
      indoorNodes: indoorNodes ?? this.indoorNodes,
      pickedPlace:
          clearPickedPlace ? null : (pickedPlace ?? this.pickedPlace),
      notice: notice,
    );
  }
}

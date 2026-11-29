import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_status_badge.dart';
import '../../../core/widgets/full_screen_image_viewer.dart';
import '../../auth_and_group/providers/auth_providers.dart';
import '../../auth_and_group/providers/trip_providers.dart';
import '../../auth_and_group/repository/auth_repository.dart';
import '../models/place_plan.dart';
import '../models/place_suggestion.dart';
import '../providers/itinerary_providers.dart';
import '../repository/itinerary_repository.dart';
import '../utils/schedule_conflict_helper.dart';
import 'add_activity_screen.dart';

class RouteMapScreen extends ConsumerStatefulWidget {
  final String tripId;
  final int dayCount;
  final String? destinationName;
  final double? initialLat;
  final double? initialLng;

  const RouteMapScreen({
    super.key,
    required this.tripId,
    this.dayCount = 14,
    this.destinationName,
    this.initialLat,
    this.initialLng,
  });

  @override
  ConsumerState<RouteMapScreen> createState() => _RouteMapScreenState();
}

class _RouteMapScreenState extends ConsumerState<RouteMapScreen> {
  GoogleMapController? mapController;
  ScaffoldMessengerState? _messenger;
  String query = '';
  late double _centerLat = widget.initialLat ?? 16.0544;
  late double _centerLon = widget.initialLng ?? 108.2022;
  bool _mapInitFailed = false;
  bool _hasLocationPermission = false;
  String? _mapStatusMessage;

  @override
  void initState() {
    super.initState();
    Future.microtask(_initMapAndSuggestions);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
  }

  @override
  void dispose() {
    _messenger?.clearSnackBars();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    final messenger = _messenger ?? ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _friendlyLocationError(Object error) {
    if (error is LocationServiceDisabledException) {
      return 'Vui lòng bật Dịch vụ vị trí (GPS) trên thiết bị.';
    }
    if (error is PermissionDeniedException) {
      return 'Chưa được cấp quyền vị trí.';
    }
    final raw = error.toString().replaceFirst('Exception: ', '').trim();
    final lower = raw.toLowerCase();
    if (lower.contains('location service') || lower.contains('service is disabled')) {
      return 'Vui lòng bật Dịch vụ vị trí (GPS) trên thiết bị.';
    }
    if (lower.contains('permission')) {
      return 'Chưa được cấp quyền vị trí.';
    }
    return raw.isEmpty ? 'Không thể lấy vị trí hiện tại.' : raw;
  }

  Future<void> _initMapAndSuggestions() async {
    try {
      try {
        final perm = await Permission.locationWhenInUse.status;
        if (mounted && (perm.isGranted || perm.isLimited)) {
          setState(() => _hasLocationPermission = true);
        }
      } catch (_) {}

      final plans = ref.read(itineraryProvider(widget.tripId)).plans;
      if (plans.isNotEmpty) {
        _centerLat = plans.first.latitude;
        _centerLon = plans.first.longitude;
      } else if ((widget.initialLat == null || widget.initialLng == null) &&
          (widget.destinationName?.trim().isNotEmpty ?? false)) {
        final resolved = await ref
            .read(placeDiscoveryRepositoryProvider)
            .resolveDestinationCoordinates(widget.destinationName!);
        if (resolved != null && mounted) {
          setState(() {
            _centerLat = resolved.lat;
            _centerLon = resolved.lon;
          });
        }
      }

      if (mapController != null) {
        final day = ref.read(selectedDayProvider(widget.tripId));
        final dayPlans = ref.read(itineraryProvider(widget.tripId)).forDay(day);
        await _fitBounds(
          dayPlans.map((p) => LatLng(p.latitude, p.longitude)).toList(),
        );
      }
      if (!mounted) return;
      await ref.read(itineraryProvider(widget.tripId).notifier).searchSuggestions(
            latitude: _centerLat,
            longitude: _centerLon,
            destinationName: widget.destinationName,
          );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _mapStatusMessage = 'Không thể tải dữ liệu bản đồ trực tuyến: $e';
      });
    }
  }

  Future<void> _fitBounds(List<LatLng> points) async {
    final controller = mapController;
    if (controller == null) return;
    try {
      if (points.isEmpty) {
        await controller.animateCamera(
          CameraUpdate.newLatLngZoom(LatLng(_centerLat, _centerLon), 12),
        );
        return;
      }
      if (points.length == 1) {
        await controller.animateCamera(
          CameraUpdate.newLatLngZoom(points.first, 14),
        );
        return;
      }
      var minLat = points.first.latitude;
      var maxLat = points.first.latitude;
      var minLng = points.first.longitude;
      var maxLng = points.first.longitude;
      for (final p in points.skip(1)) {
        minLat = math.min(minLat, p.latitude);
        maxLat = math.max(maxLat, p.latitude);
        minLng = math.min(minLng, p.longitude);
        maxLng = math.max(maxLng, p.longitude);
      }
      if ((maxLat - minLat).abs() < 0.0005 &&
          (maxLng - minLng).abs() < 0.0005) {
        await controller.animateCamera(
          CameraUpdate.newLatLngZoom(points.first, 14),
        );
        return;
      }
      await controller.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: LatLng(minLat, minLng),
            northeast: LatLng(maxLat, maxLng),
          ),
          56,
        ),
      );
    } catch (_) {}
  }

  Future<void> _centerOnCurrentLocation() async {
    try {
      if (!await _requestLocationPermission()) {
        throw Exception('Chưa được cấp quyền vị trí.');
      }
      if (mounted && !_hasLocationPermission) {
        setState(() => _hasLocationPermission = true);
      }
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw Exception('Vui lòng bật dịch vụ vị trí.');
      }
      final pos = await Geolocator.getCurrentPosition();
      await mapController?.animateCamera(
        CameraUpdate.newLatLngZoom(LatLng(pos.latitude, pos.longitude), 15),
      );
    } catch (e) {
      _showSnack(_friendlyLocationError(e));
    }
  }

  bool get _supportsNativeGoogleMap =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  Widget _buildMapSurface(
    Set<Marker> markers,
    List<LatLng> points,
    bool usedFallback,
  ) {
    if (_mapInitFailed || !_supportsNativeGoogleMap) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: AppEmptyState(
          icon: Icons.map_outlined,
          title: 'Bản đồ tương tác chưa khả dụng',
          subtitle: _mapStatusMessage ??
              'Thiếu Google Maps API Key hoặc thiết bị đang ngoại tuyến. Bạn vẫn có thể tìm và thêm địa điểm từ danh sách bên dưới.',
          actionLabel: 'Thử tải lại',
          actionIcon: Icons.refresh,
          onAction: () {
            setState(() {
              _mapInitFailed = false;
              _mapStatusMessage = null;
            });
            _initMapAndSuggestions();
          },
        ),
      );
    }

    try {
      return Stack(
        children: [
          SizedBox(
            height: 260,
            child: GoogleMap(
              initialCameraPosition: CameraPosition(
                target: LatLng(_centerLat, _centerLon),
                zoom: 12,
              ),
              myLocationEnabled: _hasLocationPermission,
              myLocationButtonEnabled: false,
              markers: markers,
              polylines: {
                if (points.length > 1)
                  Polyline(
                    polylineId: const PolylineId('route'),
                    points: points,
                    color: AppColors.primary,
                    width: 5,
                  ),
              },
              onLongPress: (pos) => _addAtCoordinates(pos),
              onMapCreated: (c) {
                try {
                  mapController = c;
                  _fitBounds(points);
                } catch (e) {
                  if (mounted) {
                    setState(() {
                      _mapInitFailed = true;
                      _mapStatusMessage =
                          'Không khởi tạo được Google Maps (kiểm tra API Key / mạng).';
                    });
                  }
                }
              },
            ),
          ),
          if (usedFallback)
            Positioned(
              left: 10,
              right: 58,
              top: 10,
              child: Material(
                elevation: 1,
                borderRadius: BorderRadius.circular(10),
                color: AppColors.amberContainer,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Text(
                    'Đang hiển thị gợi ý ngoại tuyến theo điểm đến chuyến đi.',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.onAmberContainer,
                    ),
                  ),
                ),
              ),
            ),
          Positioned(
            right: 10,
            top: 10,
            child: Column(
              children: [
                FloatingActionButton.small(
                  heroTag: 'map_fit_bounds',
                  tooltip: 'Căn vừa lộ trình',
                  backgroundColor: AppColors.surfaceContainer,
                  foregroundColor: AppColors.primary,
                  onPressed: () => _fitBounds(
                    points.isNotEmpty
                        ? points
                        : [LatLng(_centerLat, _centerLon)],
                  ),
                  child: const Icon(Icons.fit_screen_outlined, size: 20),
                ),
                const SizedBox(height: 6),
                FloatingActionButton.small(
                  heroTag: 'map_my_location',
                  tooltip: 'Vị trí của tôi',
                  backgroundColor: AppColors.surfaceContainer,
                  foregroundColor: AppColors.primary,
                  onPressed: _centerOnCurrentLocation,
                  child: const Icon(Icons.my_location, size: 20),
                ),
              ],
            ),
          ),
          Positioned(
            left: 10,
            bottom: 30,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.surfaceContainer.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  'Nhấn giữ trên bản đồ để ghim địa điểm mới',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: AppColors.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    } catch (e) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: AppEmptyState(
          icon: Icons.location_off_outlined,
          title: 'Không thể mở Google Maps',
          subtitle: 'Chi tiết: $e',
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final day = ref.watch(selectedDayProvider(widget.tripId));
    final state = ref.watch(itineraryProvider(widget.tripId));
    final plans = state.forDay(day);
    final filter = ref.watch(suggestionFilterProvider);
    final trip = ref.watch(currentTripProvider).asData?.value;
    final currentUser =
        ref.watch(authStateProvider).asData?.value ??
        ref.read(authRepositoryProvider).currentUser;
    final isHost = trip != null && currentUser != null && trip.hostId == currentUser.uid;
    final suggestions = state.suggestions
        .where((s) => filter == null || s.category == filter)
        .toList();
    final markers = <Marker>{
      ...plans.map(
        (p) => Marker(
          markerId: MarkerId(p.id),
          position: LatLng(p.latitude, p.longitude),
          infoWindow: InfoWindow(
            title: p.placeName,
            snippet: '${p.transportMode.label} • ${p.approvalStatus.label}',
          ),
        ),
      ),
      ...suggestions.map(
        (s) => Marker(
          markerId: MarkerId(s.id),
          position: LatLng(s.latitude, s.longitude),
          icon: BitmapDescriptor.defaultMarkerWithHue(_hue(s.category)),
          onTap: () => _addSuggestion(s),
        ),
      ),
    };
    final points = plans.map((p) => LatLng(p.latitude, p.longitude)).toList();
    final km = totalRouteDistanceKm(plans);
    final travelMin = estimateTravelMinutes(plans);

    return Scaffold(
      appBar: AppBar(title: const Text('Bản đồ & check-in')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Tìm địa điểm...',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => query = v),
              onSubmitted: (_) => ref
                  .read(itineraryProvider(widget.tripId).notifier)
                  .searchSuggestions(
                    query: query,
                    category: filter,
                    latitude: _centerLat,
                    longitude: _centerLon,
                    destinationName: widget.destinationName,
                  ),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final entry in <String, PlaceCategory?>{
                  'Tất cả': null,
                  'Tham quan': PlaceCategory.attraction,
                  'Ăn uống': PlaceCategory.food,
                  'Khách sạn': PlaceCategory.hotel,
                }.entries)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(
                      label: Text(entry.key),
                      selected: entry.value == filter,
                      onSelected: (_) {
                        ref.read(suggestionFilterProvider.notifier).state =
                            entry.value;
                        ref
                            .read(itineraryProvider(widget.tripId).notifier)
                            .searchSuggestions(
                              query: query,
                              category: entry.value,
                              latitude: _centerLat,
                              longitude: _centerLon,
                              destinationName: widget.destinationName,
                            );
                      },
                    ),
                  ),
              ],
            ),
          ),
          _buildMapSurface(markers, points, state.usedFallbackSuggestions),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              'Lộ trình ngày $day: ${km.toStringAsFixed(1)} km • khoảng $travelMin phút di chuyển',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(
            child: ListView(
              children: [
                if (suggestions.isEmpty && plans.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: AppEmptyState(
                      icon: Icons.explore_outlined,
                      title: 'Không có địa điểm gợi ý phù hợp',
                      subtitle:
                          'Thử từ khóa khác, nhấn giữ trên bản đồ hoặc thêm thủ công.',
                      actionLabel: 'Thêm thủ công',
                      onAction: () => _addAtCoordinates(
                        LatLng(_centerLat, _centerLon),
                      ),
                    ),
                  ),
                for (final suggestion in suggestions)
                  ListTile(
                    leading: const Icon(Icons.place, color: AppColors.primary),
                    title: Text(suggestion.name),
                    subtitle: Text(suggestion.address),
                    trailing: IconButton(
                      icon: const Icon(
                        Icons.add_circle,
                        color: AppColors.primary,
                      ),
                      onPressed: () => _addSuggestion(suggestion),
                    ),
                  ),
                for (final plan in plans)
                  ListTile(
                    title: Row(
                      children: [
                        Expanded(child: Text(plan.placeName)),
                        if (!plan.isApproved)
                          const AppStatusBadge(
                            label: 'Chờ duyệt',
                            tone: AppBadgeTone.amber,
                          ),
                      ],
                    ),
                    subtitle: Text(
                      '${plan.transportMode.label} • ${plan.isCheckedIn ? 'Đã check-in' : 'Chưa check-in'}',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isHost && !plan.isApproved)
                          TextButton(
                            onPressed: () => _approvePlan(plan),
                            child: const Text('Duyệt'),
                          ),
                        if (plan.isCheckedIn)
                          TextButton.icon(
                            onPressed: plan.checkInPhotoUrl != null &&
                                    plan.checkInPhotoUrl!.isNotEmpty
                                ? () => _showCheckInPhoto(plan)
                                : null,
                            icon: const Icon(Icons.verified, size: 18),
                            label: Text(
                              plan.checkInPhotoUrl != null &&
                                      plan.checkInPhotoUrl!.isNotEmpty
                                  ? 'Xem ảnh'
                                  : 'Đã check-in',
                            ),
                          )
                        else
                          FilledButton(
                            onPressed: () => _checkIn(plan),
                            child: const Text('Check-in'),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  double _hue(PlaceCategory c) => switch (c) {
    PlaceCategory.attraction => BitmapDescriptor.hueRed,
    PlaceCategory.food => BitmapDescriptor.hueOrange,
    PlaceCategory.hotel => BitmapDescriptor.hueGreen,
  };

  Future<void> _addAtCoordinates(LatLng pos) async {
    try {
      HapticFeedback.lightImpact();
      final day = ref.read(selectedDayProvider(widget.tripId));
      _messenger?.clearSnackBars();
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => AddActivityScreen(
            tripId: widget.tripId,
            dayCount: widget.dayCount,
            initialDay: day,
            defaultLat: pos.latitude,
            defaultLon: pos.longitude,
            destinationName: widget.destinationName,
          ),
        ),
      );
    } catch (e) {
      _showSnack('Không thể thêm địa điểm: $e');
    }
  }

  Future<void> _approvePlan(PlacePlan plan) async {
    try {
      await ref
          .read(itineraryProvider(widget.tripId).notifier)
          .save(plan.copyWith(approvalStatus: PlaceApprovalStatus.approved));
      HapticFeedback.lightImpact();
      _showSnack('Đã duyệt "${plan.placeName}" vào lịch trình.');
    } catch (e) {
      _showSnack('Không thể duyệt địa điểm: $e');
    }
  }

  Future<void> _addSuggestion(PlaceSuggestion suggestion) async {
    try {
      final day = ref.read(selectedDayProvider(widget.tripId));
      _messenger?.clearSnackBars();
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => AddActivityScreen(
            tripId: widget.tripId,
            suggestion: suggestion,
            dayCount: widget.dayCount,
            initialDay: day,
            destinationName: widget.destinationName,
          ),
        ),
      );
    } catch (e) {
      _showSnack('Không thể thêm địa điểm: $e');
    }
  }

  Future<bool> _requestLocationPermission() async {
    var status = await Permission.locationWhenInUse.status;
    if (status.isDenied) {
      status = await Permission.locationWhenInUse.request();
    }
    if (status.isPermanentlyDenied || status.isRestricted) {
      await openAppSettings();
      return false;
    }
    return status.isGranted || status.isLimited;
  }

  Future<bool> _requestCameraPermission() async {
    var status = await Permission.camera.status;
    if (status.isDenied) {
      status = await Permission.camera.request();
    }
    if (status.isPermanentlyDenied || status.isRestricted) {
      await openAppSettings();
      return false;
    }
    return status.isGranted || status.isLimited;
  }

  Future<void> _checkIn(PlacePlan plan) async {
    try {
      if (!await _requestLocationPermission()) {
        throw Exception('Chưa được cấp quyền vị trí.');
      }
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw Exception('Vui lòng bật dịch vụ vị trí.');
      }
      final position = await Geolocator.getCurrentPosition();
      final meters = Geolocator.distanceBetween(
        position.latitude,
        position.longitude,
        plan.latitude,
        plan.longitude,
      );
      if (meters > 150) {
        throw Exception(
          'Bạn đang cách điểm đến ${meters.round()} m; cần ở trong bán kính 150 m.',
        );
      }
      if (!await _requestCameraPermission()) {
        throw Exception('Chưa được cấp quyền camera để chụp ảnh check-in.');
      }
      final image = await ImagePicker().pickImage(
        source: ImageSource.camera,
        imageQuality: 80,
      );
      if (image == null || !mounted) return;
      await ref.read(itineraryRepositoryProvider).checkIn(plan, image);
      _showSnack('Check-in thành công!');
    } catch (e) {
      _showSnack(_friendlyLocationError(e));
    }
  }

  void _showCheckInPhoto(PlacePlan plan) {
    final url = plan.checkInPhotoUrl;
    if (url == null || url.isEmpty) return;
    FullScreenImageViewer.open(
      context,
      imageUrl: url,
      title: 'Check-in: ${plan.placeName}',
    );
  }
}

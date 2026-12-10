import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:medialog_fias/medialog_fias.dart';

/// Настройка набора регионов для регионального импорта ГАР.
class RegionSelectionPanel extends StatefulWidget {
  const RegionSelectionPanel({
    super.key,
    required this.dataDirectory,
    required this.downloadAllRegions,
    required this.selectedRegionCodes,
    required this.onChanged,
  });

  final String dataDirectory;
  final bool downloadAllRegions;
  final Set<String> selectedRegionCodes;
  final void Function(bool downloadAllRegions, Set<String> selectedCodes)
  onChanged;

  @override
  State<RegionSelectionPanel> createState() => _RegionSelectionPanelState();
}

class _RegionSelectionPanelState extends State<RegionSelectionPanel> {
  final TextEditingController _searchController = TextEditingController();
  List<GarRegionInfo> _regions = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRegions());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadRegions() async {
    try {
      final databasePath =
          '${widget.dataDirectory}${Platform.pathSeparator}classifier'
          '${Platform.pathSeparator}gar.sqlite';
      final databaseFile = File(databasePath);
      if (!await databaseFile.exists()) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error =
              'Список регионов появится после установки полного выпуска ГАР.';
        });
        return;
      }

      final database = GarDatabase.open(databasePath);
      try {
        final regions = GarClassifierRepository(database).listRegions();
        if (!mounted) return;
        setState(() {
          _regions = regions;
          _loading = false;
          if (regions.isEmpty) {
            _error = 'В локальном классификаторе не найдены регионы.';
          }
        });
      } finally {
        database.close();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Не удалось прочитать список регионов: $error';
      });
    }
  }

  void _toggleRegion(String code, bool selected) {
    final updated = Set<String>.from(widget.selectedRegionCodes);
    if (selected) {
      updated.add(code);
    } else {
      updated.remove(code);
    }
    widget.onChanged(false, updated);
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchController.text.trim().toLowerCase();
    final filtered = _regions
        .where((region) {
          return query.isEmpty ||
              region.code.toLowerCase().contains(query) ||
              region.name.toLowerCase().contains(query);
        })
        .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: widget.downloadAllRegions,
          onChanged: (value) =>
              widget.onChanged(value ?? true, widget.selectedRegionCodes),
          title: const Text('Устанавливать все регионы'),
          subtitle: const Text(
            'Архив ФНС скачивается целиком. Здесь задаётся состав локального классификатора.',
          ),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _searchController,
          enabled:
              !widget.downloadAllRegions && !_loading && _regions.isNotEmpty,
          decoration: InputDecoration(
            labelText: 'Поиск региона',
            hintText: 'Номер или название региона',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _searchController.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Очистить поиск',
                    onPressed: () {
                      _searchController.clear();
                      setState(() {});
                    },
                    icon: const Icon(Icons.clear),
                  ),
            border: const OutlineInputBorder(),
            isDense: true,
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Text(
              widget.downloadAllRegions
                  ? 'Выбраны все регионы'
                  : 'Выбрано: ${widget.selectedRegionCodes.length} из ${_regions.length}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const Spacer(),
            if (!widget.downloadAllRegions && _regions.isNotEmpty)
              TextButton(
                onPressed: () => widget.onChanged(
                  false,
                  _regions.map((region) => region.code).toSet(),
                ),
                child: const Text('Выбрать все'),
              ),
            if (!widget.downloadAllRegions &&
                widget.selectedRegionCodes.isNotEmpty)
              TextButton(
                onPressed: () => widget.onChanged(false, <String>{}),
                child: const Text('Снять выбор'),
              ),
          ],
        ),
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          )
        else
          Container(
            height: 300,
            decoration: BoxDecoration(
              border: Border.all(color: Theme.of(context).dividerColor),
              borderRadius: BorderRadius.circular(8),
            ),
            child: filtered.isEmpty
                ? const Center(child: Text('Ничего не найдено.'))
                : SingleChildScrollView(
                    child: DataTable(
                      columns: const [
                        DataColumn(label: Text('')),
                        DataColumn(label: Text('№ региона')),
                        DataColumn(label: Text('Название региона')),
                      ],
                      rows: filtered
                          .map((region) {
                            return DataRow(
                              cells: [
                                DataCell(
                                  Checkbox(
                                    value: widget.selectedRegionCodes.contains(
                                      region.code,
                                    ),
                                    onChanged: widget.downloadAllRegions
                                        ? null
                                        : (value) => _toggleRegion(
                                            region.code,
                                            value ?? false,
                                          ),
                                  ),
                                ),
                                DataCell(Text(region.code.padLeft(2, '0'))),
                                DataCell(Text(region.name)),
                              ],
                            );
                          })
                          .toList(growable: false),
                    ),
                  ),
          ),
        const SizedBox(height: 8),
        Text(
          'Архив ФНС всегда скачивается целиком. Выбор регионов будет ограничивать '
          'состав данных при установке. Сейчас импортёр ещё устанавливает '
          'полный общероссийский набор.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

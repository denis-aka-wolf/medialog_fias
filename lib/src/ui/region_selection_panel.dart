import 'package:material_ui/material_ui.dart';
import 'package:medialog_fias/medialog_fias.dart';

/// Настройка набора регионов для регионального импорта ГАР.
class RegionSelectionPanel extends StatefulWidget {
  const RegionSelectionPanel({
    super.key,
    required this.downloadAllRegions,
    required this.selectedRegionCodes,
    required this.onChanged,
  });

  final bool downloadAllRegions;
  final Set<String> selectedRegionCodes;
  final void Function(bool downloadAllRegions, Set<String> selectedCodes)
  onChanged;

  @override
  State<RegionSelectionPanel> createState() => _RegionSelectionPanelState();
}

class _RegionSelectionPanelState extends State<RegionSelectionPanel> {
  final TextEditingController _searchController = TextEditingController();
  final List<FiasRegionInfo> _regions = FiasRegionCatalog.regions;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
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
          enabled: !widget.downloadAllRegions,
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
                              DataCell(Text(region.code)),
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
          'Справочник регионов встроен в приложение и доступен без установленного '
          'ГАР. Архив ФНС скачивается целиком; выбранные регионы будут '
          'учитываться на этапе импорта.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

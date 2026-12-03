import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../domain/services/unity_ar_route.dart';

/// TEMPORARY developer option (`kAllowTestStartNode`): the label of the
/// extra tile in the "Choose my entrance" sheet.
const String testStartNodeLabel = 'Test: start from any node';
const String testStartNodeTitleText = 'Test start node';
const String testStartNodeSearchHint = 'Search name, label or node id';

/// TEMPORARY: lists [nodes] (from [testStartNodes]) as "name or label
/// (…last 6 of id)", with a search box that matches the name, the label or
/// the full id. Pops the chosen node's id.
class TestStartNodePicker extends StatefulWidget {
  final List<TestStartNode> nodes;

  const TestStartNodePicker({super.key, required this.nodes});

  @override
  State<TestStartNodePicker> createState() => _TestStartNodePickerState();
}

class _TestStartNodePickerState extends State<TestStartNodePicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final e in widget.nodes)
        if (testStartNodeMatches(e.node, _query)) e,
    ];
    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.primaryMaroon,
        foregroundColor: Colors.white,
        title: const Text(testStartNodeTitleText),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: testStartNodeSearchHint,
                border: OutlineInputBorder(),
              ),
              onChanged: (q) => setState(() => _query = q),
            ),
          ),
          Expanded(
            child: shown.isEmpty
                ? const Center(child: Text('No nodes match.'))
                : ListView.builder(
                    itemCount: shown.length,
                    itemBuilder: (_, i) {
                      final e = shown[i];
                      return ListTile(
                        dense: true,
                        leading: const Icon(Icons.place_outlined),
                        title: Text(testStartNodeTitle(e.node)),
                        subtitle: Text('Floor ${e.plan.floorNumber}'),
                        onTap: () => Navigator.of(context).pop(e.node.id),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

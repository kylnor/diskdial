#!/usr/bin/env python3
"""Source checks supplement typed metadata-only and interaction regression tests."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
source = root / 'Sweepward'
new = [source / path for path in (
    'Models/KnownPaths.swift', 'Models/ItemMetadata.swift', 'Services/ItemExplainer.swift',
    'Services/ModelExplainer.swift', 'Services/ItemFactsProvider.swift',
    'Views/Components/ExplainPopover.swift', 'Views/Components/ExplainButton.swift')]
for path in new:
    text = path.read_text()
    for forbidden in ('collector.add', 'removeItem', 'trashItem', 'onSelect', 'URLSession', 'Data(contentsOf:', 'String(contentsOf:', 'FileHandle'):
        assert forbidden not in text, (path, forbidden)
imports = [p for p in source.rglob('*.swift') if 'import FoundationModels' in p.read_text()]
assert imports == [source / 'Services/ModelExplainer.swift'], imports
assert 'FileManager' not in (source / 'Models/KnownPaths.swift').read_text()
print('Explainer boundaries: metadata-only model, single on-device importer, no cleanup or network actions.')

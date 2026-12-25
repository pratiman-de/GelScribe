"""File > Export All Figures...: a folder and the formats, then every figure into it (Workspace.export_all does the writing)."""
from __future__ import annotations

from pathlib import Path

from PySide6.QtCore import Qt
from PySide6.QtWidgets import QApplication, QCheckBox, QDialog, QFileDialog, QHBoxLayout, QLabel, QLineEdit, QPushButton, QVBoxLayout

from . import dialogs
from .editors import button, label
from .figure_actions import EXPORT_ALL_CHOICES


class ExportAllDialog(QDialog):
    """Where to and as what. Export is off while no format is ticked."""

    def __init__(self, parent, ws, folder: str):
        super().__init__(parent)
        self.setWindowTitle("Export All Figures")
        self.setWindowFlag(Qt.WindowType.WindowContextHelpButtonHint, False)
        self.setModal(True)
        v = QVBoxLayout(self)
        v.setContentsMargins(20, 20, 20, 20)
        v.setSpacing(12)
        head = QLabel(f"Export {ws.figure_count} figures" if ws.figure_count > 1 else "Export the figure")
        head.setObjectName("msgHeading")
        v.addWidget(head)
        v.addWidget(label(f"One file for each figure and format, named “{ws.project_name} - figure's name”.", "caption"))
        row = QHBoxLayout()
        self.folder = QLineEdit(folder)
        self.folder.setMinimumWidth(320)
        self.folder.textChanged.connect(self._changed)
        row.addWidget(self.folder, 1)
        row.addWidget(button("Choose Folder…", self._choose))
        v.addLayout(row)
        row = QHBoxLayout()
        row.setSpacing(14)
        row.addWidget(QLabel("Formats:"))
        saved = ws.export_all_formats
        self.boxes: dict[str, QCheckBox] = {}
        for title, ext in EXPORT_ALL_CHOICES:
            b = QCheckBox(title)
            b.setChecked(ext in saved)
            b.toggled.connect(self._changed)
            self.boxes[ext] = b
            row.addWidget(b)
        row.addStretch(1)
        v.addLayout(row)
        self.why = label("", "warn")
        v.addWidget(self.why)
        note = ws.guessed_figures_note
        if note:
            v.addWidget(label(note, "warn"))
        bar = QHBoxLayout()
        bar.setSpacing(8)
        bar.addStretch(1)
        self.cancel = QPushButton("Cancel")
        self.go = QPushButton("Export")
        for b, primary in ((self.cancel, False), (self.go, True)):
            b.setProperty("dialog", True)
            b.setProperty("primary", primary)
            b.setAutoDefault(False)
            bar.addWidget(b)
        self.go.setDefault(True)
        self.cancel.clicked.connect(self.reject)
        self.go.clicked.connect(self.accept)
        v.addLayout(bar)
        self._changed()

    def _choose(self):
        path = QFileDialog.getExistingDirectory(self, "Choose a folder for the figures", self.folder.text())
        if path:
            self.folder.setText(path)

    @property
    def formats(self) -> list:
        return [ext for ext, b in self.boxes.items() if b.isChecked()]

    def _changed(self, *_):
        why = "Choose a folder." if not self.folder.text().strip() else "" if self.formats else "Choose at least one format."
        self.why.setText(why)
        self.why.setVisible(bool(why))
        self.go.setEnabled(not why)


def export_all(window) -> None:
    """Asks where and as what, then what needs a yes (changed images, files already there), and writes the figures."""
    ws, ctl = window.ws, window.ctl
    if not ws.has_image:
        return
    ws.finish_open_edits()
    box = ExportAllDialog(window, ws, ctl.last_export_dir())
    if box.exec() != QDialog.DialogCode.Accepted:
        return
    folder, formats = Path(box.folder.text().strip()).expanduser(), box.formats
    ws.set_export_all_formats(formats)
    changed = ws.changed_figure_warnings   # the question one figure's export asks, once for them all
    if changed and dialogs.ask(window, "Some gels' images have changed", "\n".join(changed), ("Export Anyway", "Cancel")) != "Export Anyway":
        return
    there = [t[2] for t in ws.export_all_targets(folder, formats) if t[2].exists()]
    if there:
        text = f"{there[0].name} is already in {folder.name}." if len(there) == 1 else f"{len(there)} of the files are already in {folder.name}."
        if dialogs.ask(window, "Replace the files that are already there?", text, ("Replace", "Cancel")) != "Replace":
            return
    QApplication.setOverrideCursor(Qt.CursorShape.WaitCursor)
    try:
        written, problems = ws.export_all(folder, formats)
    finally:
        QApplication.restoreOverrideCursor()
    if written:
        ctl.set_last_export_dir(folder)
        ws.say_done(f"Saved {len(written)} file{'' if len(written) == 1 else 's'} in {folder.name}", written)
    if problems:
        window.show_problem("Some figures weren't exported" if written else "Can't export the figures", "\n".join(problems))

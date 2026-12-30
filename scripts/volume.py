from pathlib import Path

# dmgbuild passes the notarized bundle and the two-resolution illustration.
application = Path(defines["app"]).resolve()
files = [str(application)]
icon = str(application / "Contents/Resources/Jarvis.icns")
symlinks = {"Applications": "/Applications"}
background = str(Path(defines["art"]).resolve())
window_rect = ((180, 170), (576, 336))
icon_size = 112
text_size = 13
icon_locations = {application.name: (142, 150), "Applications": (434, 150)}

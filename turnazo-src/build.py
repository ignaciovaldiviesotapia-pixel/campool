# Arma la web final: index.html (app real), demo.html (demo con datos de ejemplo)
import pathlib
R=pathlib.Path(__file__).parent
style=(R/'src/style.part').read_text()
app=(R/'src/app.html').read_text().replace('<!--STYLE-->',style)
(R/'index.html').write_text(app)
(R/'demo.html').write_text((R/'src/demo.html').read_text())
print('ok', len(app))

"""Adds to the home folder of the demo what the pictures of the page show: a website with a history, and a program.
python3 page_demo.py HOME. The other systems have the same files."""
import os
import subprocess
import sys

home = sys.argv[1]
site = os.path.join(home, "Documents", "Website")

def put(path, text):
    path = os.path.join(home, "Documents", path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as file:
        file.write(text)

def git(*arguments, when=None):
    environment = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
    if when:
        environment.update(GIT_AUTHOR_DATE=when + " +0200", GIT_COMMITTER_DATE=when + " +0200")
    subprocess.run(["git", "-C", site, *arguments], check=True, env=environment, stdout=subprocess.DEVNULL)

def commit(text, when):
    git("add", "-A")
    git("commit", "-q", "-m", text, when=when)

put("Code/report.py", '''# Adds up the hours of every project.
import csv
from collections import defaultdict

def hours(path):
    total = defaultdict(float)
    with open(path, encoding="utf-8") as file:
        for row in csv.DictReader(file):
            total[row["project"]] += float(row["hours"])
    return total

def share(part, total):
    """How much of the whole time a project takes."""
    return 100 * part / total if total else 0.0

totals = hours("hours.csv")
everything = sum(totals.values())

for name, value in sorted(totals.items()):
    print(f"{name:<12} {value:6.1f} h {share(value, everything):5.1f} %")

print(f"{'total':<12} {everything:6.1f} h")
''')

button = '    <a class="button" href="trips.html">See all trips</a>\n'
page = '''<!DOCTYPE html>
<html lang="en">
  <head>
    <title>Mountain trips</title>
    <link rel="stylesheet" href="style.css">
  </head>
  <body class="home">
    <!-- The first page -->
    <h1>Mountain trips</h1>
''' + button + '''  </body>
</html>
'''
css = ''':root {
  --accent: #3b82f6;
  --text: #1f2937;
}

body {
  font: 16px/1.5 system-ui;
  color: var(--text);
  margin: 0 auto;
  max-width: 720px;
}

.button {
  background: var(--accent);
  border-radius: 6px;
  color: white;
  padding: 8px 16px;
}
'''
besseggen = "      <li>Besseggen, July</li>\n"
trips = '''<!DOCTYPE html>
<html lang="en">
  <head><title>All trips</title></head>
  <body>
    <h1>All trips</h1>
    <ul>
      <li>Trolltunga, June</li>
''' + besseggen + '''    </ul>
  </body>
</html>
'''
os.makedirs(site)
git("init", "-q", "-b", "main")
git("config", "user.name", "Alex")
git("config", "user.email", "alex@example.com")
put("Website/index.html", page.replace(button, ""))
put("Website/README.md", "# Mountain trips\n\nPhotos and routes from our trips.\n")
commit("First page", "2026-06-15 09:12:00")
put("Website/style.css", css.replace("  margin: 0 auto;\n  max-width: 720px;\n", "").split(".button")[0].rstrip() + "\n")
commit("Colors and fonts", "2026-06-16 18:40:00")
put("Website/trips.html", trips.replace(besseggen, ""))
put("Website/index.html", page)
commit("List of trips", "2026-06-18 20:05:00")
put("Website/style.css", css)
commit("A button on the first page", "2026-06-21 11:30:00")
put("Website/trips.html", trips)
commit("Add Besseggen", "2026-06-23 21:48:00")
put("Website/style.css", css.replace("#3b82f6", "#0f766e").replace("border-radius: 6px", "border-radius: 10px").replace(
    "  padding: 8px 16px;\n}\n", "  padding: 10px 20px;\n  transition: transform 0.2s;\n}\n\n.button:hover {\n  transform: translateY(-2px);\n}\n"))
put("Website/index.html", page.replace("See all trips", "See all our trips"))
put("Website/README.md", "# Mountain trips\n\nPhotos, maps and routes from our trips.\n")

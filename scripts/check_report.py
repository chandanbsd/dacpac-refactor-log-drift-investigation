"""Check SqlPackage XML without depending on indentation or attribute order."""
import sys
import xml.etree.ElementTree as ET

path, expected = sys.argv[1:]
try:
    root = ET.parse(path).getroot()
except (OSError, ET.ParseError) as error:
    sys.exit(f"Cannot read {path}: {error}")

drift = "{http://schemas.microsoft.com/sqlserver/dac/DriftReport/2012/02}"
deploy = "{http://schemas.microsoft.com/sqlserver/dac/DeployReport/2012/02}"


def check(condition):
    if not condition:
        sys.exit(f"Expected {expected} in {path}, got:\n{ET.tostring(root, encoding='unicode')}")


if expected in ("empty", "notes"):
    check(root.tag == drift + "DriftReport")
    check([child.tag for child in root] ==
          [drift + name for name in ("Additions", "Removals", "Modifications")])
    if expected == "empty":
        check(all(len(section) == 0 for section in root))
        check(not "".join(root.itertext()).strip())
    else:
        check(root.find(f"{drift}Additions/{drift}Object[@Name='[Notes]'][@Parent='[dbo].[Student]']") is not None)
else:
    check(root.tag == deploy + "DeploymentReport")
    operations = root.findall(f"{deploy}Operations/{deploy}Operation")
    check(len(operations) == 1 and operations[0].get("Name") == expected)
    if expected == "Rename":
        items = operations[0].findall(deploy + "Item")
        check(len(items) == 1 and items[0].get("Type") == "SqlSimpleColumn"
              and items[0].get("Value") == "[dbo].[Student].[GivenName]")

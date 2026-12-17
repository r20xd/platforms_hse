import json
import os
from getpass import getpass
from html.parser import HTMLParser
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import HTTPCookieProcessor, Request, build_opener

url = os.getenv("SUPERSET_URL", "http://127.0.0.1:8088").rstrip("/")
client = build_opener(HTTPCookieProcessor())
headers = {"Content-Type": "application/json", "Referer": url + "/"}


class LoginForm(HTMLParser):
    csrf_token = None

    def handle_starttag(self, tag, attrs):
        fields = dict(attrs)
        if tag == "input" and fields.get("name") == "csrf_token":
            self.csrf_token = fields.get("value")


def api(path, body=None, method="GET", query=None):
    endpoint = url + "/api/v1/" + path
    if query:
        endpoint += "?" + urlencode({"q": query})
    data = json.dumps(body).encode() if body is not None else None
    request = Request(endpoint, data, headers, method=method)
    try:
        with client.open(request, timeout=60) as response:
            return json.load(response)
    except HTTPError as error:
        detail = "" if path.startswith("security/") else error.read().decode(errors="replace")[:500]
        raise SystemExit(f"{method} {path} — HTTP {error.code} {detail}") from error
    except (URLError, TimeoutError, ValueError) as error:
        raise SystemExit(f"Проверьте адрес Superset {url} — {error}") from error


def find(resource, field, name):
    query = f"(filters:!((col:{field},opr:eq,value:'{name}')))"
    result = api(resource + "/", query=query)
    if result["count"] > 1:
        raise SystemExit(f"В Superset несколько объектов с именем {name}")
    if result["count"]:
        item = result["result"][0]
        if item[field] != name:
            raise SystemExit(f"Проверьте имя объекта {name}")
        return item


def list_items(resource):
    items = []
    page = 0
    while True:
        result = api(resource + "/", query=f"(page:{page},page_size:100)")
        items.extend(result["result"])
        if not result["result"] or len(items) >= result["count"]:
            return items
        page += 1


def connection_id():
    databases = list_items("database")
    if not databases:
        databases = [item["database"] for item in list_items("dataset") if item.get("database")]
    names = {str(db["id"]): db["database_name"] for db in databases}
    if not names:
        raise SystemExit("Superset не показал подключений для student. Проверьте список Database в SQL Lab.")
    matches = [key for key, name in names.items() if name.strip().lower() == "idp"]
    if len(matches) == 1:
        return int(matches[0])
    for key, name in names.items():
        print(key, name)
    chosen = input("ID подключения Cloudberry к базе idp: ").strip()
    if chosen not in names:
        raise SystemExit("Выберите ID из списка подключений")
    return int(chosen)


login = api("security/login", {"username": "student", "password": getpass("Пароль Superset: "), "provider": "db",}, "POST")
headers["Authorization"] = "Bearer " + login["access_token"]

form = LoginForm()
try:
    with client.open(url + "/login/", timeout=60) as page:
        form.feed(page.read().decode("utf-8"))
except (URLError, TimeoutError, UnicodeError) as error:
    raise SystemExit(f"Ошибка получения формы входа Superset — {error}") from error
if not form.csrf_token:
    raise SystemExit("В форме входа Superset отсутствует CSRF-токен")
headers["X-CSRFToken"] = form.csrf_token

dataset_name = "team13_taxi_hourly"
sql = Path("hourly.sql").read_text().strip().rstrip(";")
dataset = find("dataset", "table_name", dataset_name)
if dataset:
    if dataset["schema"] != "team13" or (dataset["sql"] or "").strip().rstrip(";") != sql:
        raise SystemExit(f"Проверьте схему и SQL существующего датасета {dataset_name}")
    dataset_id = dataset["id"]
else:
    dataset_id = api("dataset/", {
        "database": connection_id(), "schema": "team13", "table_name": dataset_name, "sql": sql,
    }, "POST")["id"]
print(dataset_name, dataset_id)

title = "team13_user13"
dashboard = find("dashboard", "dashboard_title", title)
if not dashboard:
    dashboard = api("dashboard/", {"dashboard_title": title}, "POST")
dashboard_id = dashboard["id"]

layout = {
    "DASHBOARD_VERSION_KEY": "v2",
    "ROOT_ID": {"id": "ROOT_ID", "type": "ROOT", "children": ["GRID_ID"]},
    "GRID_ID": {"id": "GRID_ID", "type": "GRID", "parents": ["ROOT_ID"], "children": ["ROW-1"]},
    "ROW-1": {"id": "ROW-1", "type": "ROW", "parents": ["ROOT_ID", "GRID_ID"],
              "children": [], "meta": {"background": "BACKGROUND_TRANSPARENT"}},
}
for column, viz_type, label, pattern in [
    ("trips", "echarts_timeseries_bar", "Поездки", ",.0f"),
    ("revenue_usd", "echarts_timeseries_line", "Выручка, USD", ",.2f"),
]:
    name = f"team13_{column}_by_hour"
    params = {
        "datasource": f"{dataset_id}__table", "viz_type": viz_type,
        "x_axis": "pickup_hour", "x_axis_title": "Час посадки",
        "x_axis_title_margin": 30, "y_axis_title_margin": 90,
        "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": column},
                     "aggregate": "SUM", "label": label, "hasCustomLabel": True}],
        "groupby": [], "adhoc_filters": [], "time_range": "No filter",
        "row_limit": 24, "show_legend": False, "y_axis_format": pattern,
        "y_axis_title": label, "x_axis_sort": "name", "x_axis_sort_asc": True,
    }
    values = {
        "datasource_id": dataset_id, "datasource_type": "table", "viz_type": viz_type,
        "params": json.dumps(params),
    }
    chart = find("chart", "slice_name", name)
    if chart:
        if chart["datasource_id"] != dataset_id:
            raise SystemExit(f"У графика {name} другой датасет")
        dashboard_ids = {item["id"] for item in chart["dashboards"]}
        values["dashboards"] = sorted(dashboard_ids | {dashboard_id})
        api(f"chart/{chart['id']}", values, "PUT")
    else:
        chart = api("chart/", {**values, "slice_name": name, "dashboards": [dashboard_id]}, "POST")
    chart_id = chart["id"]
    print(name, chart_id)
    key = f"CHART-{chart_id}"
    layout["ROW-1"]["children"].append(key)
    layout[key] = {
        "id": key, "type": "CHART", "parents": ["ROOT_ID", "GRID_ID", "ROW-1"],
        "children": [], "meta": {"chartId": chart_id, "sliceName": name, "width": 6, "height": 50},
    }

api(f"dashboard/{dashboard_id}", {"position_json": json.dumps(layout), "published": True}, "PUT")
print(title, f"/superset/dashboard/{dashboard_id}/")

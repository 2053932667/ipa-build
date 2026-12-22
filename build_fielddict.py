import json
from openpyxl import Workbook
from openpyxl.styles import Font, PatternFill, Alignment, Border, Side
from openpyxl.utils import get_column_letter

d = json.load(open("car-data-报文样例.json"))
m = {}
for i in (1, 2, 3):
    m.update(json.load(open(f"fieldmap_{i}.json")))

wb = Workbook()
ws = wb.active
ws.title = "字段字典"

PURPLE = "5B3FA8"
head_fill = PatternFill("solid", fgColor=PURPLE)
head_font = Font(bold=True, color="FFFFFF", size=11)
thin = Side(style="thin", color="D8D3E6")
border = Border(left=thin, right=thin, top=thin, bottom=thin)

headers = ["序号", "字段名", "中文含义", "取值 / 口径说明", "本次样例值"]
ws.append(headers)
for c in range(1, len(headers) + 1):
    cell = ws.cell(row=1, column=c)
    cell.fill = head_fill
    cell.font = head_font
    cell.alignment = Alignment(horizontal="center", vertical="center")
    cell.border = border

def fmt(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (dict, list)):
        return f"<{type(v).__name__}，{len(v)} 项>"
    s = str(v)
    return s if s != "" else "（空字符串）"

for idx, key in enumerate(sorted(d.keys()), start=1):
    cn, note = m[key]
    ws.append([idx, key, cn, note, fmt(d[key])])

for row in ws.iter_rows(min_row=2, max_row=ws.max_row, max_col=5):
    for cell in row:
        cell.border = border
        cell.alignment = Alignment(vertical="top", wrap_text=(cell.column in (3, 4)))
    row[0].alignment = Alignment(horizontal="center", vertical="top")
    row[1].font = Font(name="Consolas", size=10)

widths = [6, 40, 26, 62, 22]
for i, w in enumerate(widths, start=1):
    ws.column_dimensions[get_column_letter(i)].width = w
ws.freeze_panes = "A2"
ws.auto_filter.ref = f"A1:E{ws.max_row}"

# ---- 嵌套结构 ----
ws2 = wb.create_sheet("嵌套结构")
ws2.append(["父字段", "子字段", "中文含义", "取值 / 口径说明"])
for c in range(1, 5):
    cell = ws2.cell(row=1, column=c)
    cell.fill = head_fill
    cell.font = head_font
    cell.alignment = Alignment(horizontal="center", vertical="center")
    cell.border = border

nested = [
    ("air", "status", "空调开关", "\"0\"=关，\"1\"=开（字符串）"),
    ("air", "temperature", "空调设定温度", "摄氏度字符串，26"),
    ("air", "wind", "风量档位", "字符串，3"),
    ("driveMotorData[]", "num", "电机序号", "1"),
    ("driveMotorData[]", "type", "电机类型", "0=驱动电机"),
    ("driveMotorData[]", "state", "电机状态", "3=待机"),
    ("driveMotorData[]", "revolutionSpeed", "电机转速", "rpm"),
    ("driveMotorData[]", "torque", "电机扭矩", "N·m"),
    ("driveMotorData[]", "temperature", "电机温度", "℃"),
    ("driveMotorData[]", "controllerTemperature", "电机控制器温度", "℃"),
    ("driveMotorData[]", "controllerInputVoltage", "控制器输入电压", "V"),
    ("driveMotorData[]", "controllerDcBusCurrent", "控制器母线电流", "A"),
    ("nevChargeSystemVoltageDtoList[]", "batteryCount", "电池包单体总数", "114"),
    ("nevChargeSystemVoltageDtoList[]", "currentBatteryCount", "本帧上报单体数", "分帧上报时小于总数"),
    ("nevChargeSystemVoltageDtoList[]", "currentBatteryStartNum", "本帧起始单体序号", "分帧起始下标"),
    ("nevChargeSystemVoltageDtoList[]", "batteryVoltage", "各单体电压数组", "V，元素个数=batteryCount"),
    ("nevChargeSystemVoltageDtoList[]", "chargeSystemVoltage", "该电池箱总电压", "V"),
    ("nevChargeSystemVoltageDtoList[]", "chargeSystemCurrent", "该电池箱总电流", "A"),
    ("nevChargeSystemVoltageDtoList[]", "childSystemNum", "子系统（电池箱）编号", "1"),
    ("nevChargeSystemTemperatureDtoList[]", "chargeTemperatureProbeNum", "温度探针数量", "15"),
    ("nevChargeSystemTemperatureDtoList[]", "probeTemperatures", "各探针温度数组", "℃，元素个数=探针数"),
    ("nevChargeSystemTemperatureDtoList[]", "childSystemNum", "子系统（电池箱）编号", "1"),
]
for row in nested:
    ws2.append(list(row))
for row in ws2.iter_rows(min_row=2, max_row=ws2.max_row, max_col=4):
    for cell in row:
        cell.border = border
        cell.alignment = Alignment(vertical="top", wrap_text=(cell.column in (3, 4)))
    row[0].font = Font(name="Consolas", size=10)
    row[1].font = Font(name="Consolas", size=10)
for i, w in enumerate([34, 28, 26, 46], start=1):
    ws2.column_dimensions[get_column_letter(i)].width = w
ws2.freeze_panes = "A2"

wb.save("车况字段字典-242字段.xlsx")
print("saved", ws.max_row - 1, "fields,", ws2.max_row - 1, "nested")

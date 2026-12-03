extends StyleBox

# 中间那段不拉伸的九宫格（通行证海洋皮肤用，ui/theme/PassSkin.gd）。
#
# StyleBoxTexture 只能切九宫格，中间一列 / 一行会被拉长。海洋那套框上沿正中有贝壳、按钮
# 底边正中有珍珠，横着一拉就变形。这里每个方向切成「定、拉、定、拉、定…」任意多段：
# 定段按 pixel_scale 原样画，拉段按原长比例分剩下的长度；不够长时定段一起等比缩（不会画出界）。
# 只有四个分段点（定、拉、定）时就是普通九宫格；只有两个点就是整张缩放。
#
# 坐标都按「原图像素」（美术交的原图，tools/pass_skin_ocean_prep.py 缩小之前）：
#   source  原图宽高
#   frame   控件矩形对应原图哪一块；框外那圈（贝壳、珊瑚、透明边）画到控件外面
#   xs / ys 分段点，含 0 和原图宽 / 高
# 贴图实际多大不管（prep 脚本缩过），画的时候按比例换算到贴图像素。
#
# 内容边距用 StyleBox 自带的 content_margin_*（PassSkin 里按逻辑像素设好）。
# 放在 ui/theme/：procedural_ui_ratchet 不数这个目录。

var texture: Texture2D
var source := Vector2.ONE
var frame := Rect2()
var xs := PackedFloat32Array()
var ys := PackedFloat32Array()
var pixel_scale := 1.0
var modulate := Color.WHITE
# 先往里缩这么多（逻辑像素 左 上 右 下）再画：进度条的填充要画在槽的窗口里。
var inset := Vector4.ZERO


func _draw(to_canvas_item: RID, rect: Rect2) -> void:
	if texture == null or xs.size() < 2 or ys.size() < 2:
		return
	var outer := _outer(rect)
	if outer.size.x < 1.0 or outer.size.y < 1.0:
		return
	var dx := _lengths(xs, outer.size.x)
	var dy := _lengths(ys, outer.size.y)
	var k := texture.get_size() / source
	var rid := texture.get_rid()
	var y := outer.position.y
	for j in ys.size() - 1:
		var x := outer.position.x
		for i in xs.size() - 1:
			if dx[i] > 0.01 and dy[j] > 0.01:
				var src := Rect2(xs[i] * k.x, ys[j] * k.y, (xs[i + 1] - xs[i]) * k.x, (ys[j + 1] - ys[j]) * k.y)
				RenderingServer.canvas_item_add_texture_rect_region(to_canvas_item,
					Rect2(x, y, dx[i], dy[j]), rid, src, modulate, false, true)
			x += dx[i]
		y += dy[j]


func _get_draw_rect(rect: Rect2) -> Rect2:
	return _outer(rect)


# 控件矩形 -> 整张图画在哪：先按 inset 缩，再往外扩出框外那圈。
func _outer(rect: Rect2) -> Rect2:
	var pos := rect.position + Vector2(inset.x, inset.y)
	var size := rect.size - Vector2(inset.x + inset.z, inset.y + inset.w)
	var before := frame.position * pixel_scale
	var after := (source - frame.end) * pixel_scale
	return Rect2(pos - before, size + before + after)


# 每段画多长。偶数段（定）按原长 × pixel_scale；奇数段（拉）按原长比例分剩下的。
# 剩下的是负数（框太小）或者根本没有拉段：定段一起等比缩放，正好填满。
func _lengths(stops: PackedFloat32Array, total: float) -> PackedFloat32Array:
	var fixed := 0.0
	var stretch := 0.0
	for i in stops.size() - 1:
		var seg := stops[i + 1] - stops[i]
		if i % 2 == 0:
			fixed += seg * pixel_scale
		else:
			stretch += seg
	var spare := total - fixed
	var squeeze := 1.0
	if spare < 0.0 or stretch <= 0.0:
		squeeze = total / fixed if fixed > 0.0 else 0.0
		spare = 0.0
	var out := PackedFloat32Array()
	out.resize(stops.size() - 1)
	for i in stops.size() - 1:
		var seg := stops[i + 1] - stops[i]
		out[i] = seg * pixel_scale * squeeze if i % 2 == 0 else spare * seg / stretch
	return out

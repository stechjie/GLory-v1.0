extends Control

# Matches the APK panel: scale the sides by height, stretch only the middle.
const PARCHMENT := preload("res://assets/ui/room_parchment/friends.png")
const SIDE_WIDTH := 155.0

func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		queue_redraw()

func _draw() -> void:
	if size.x <= 0.0 or size.y <= 0.0:
		return
	var paper := PARCHMENT.get_size()
	var side := minf(SIDE_WIDTH * size.y / paper.y, size.x * 0.5)
	var middle := size.x - side * 2.0
	draw_texture_rect_region(PARCHMENT, Rect2(0.0, 0.0, side, size.y),
		Rect2(0.0, 0.0, SIDE_WIDTH, paper.y))
	if middle > 0.0:
		draw_texture_rect_region(PARCHMENT, Rect2(side, 0.0, middle, size.y),
			Rect2(SIDE_WIDTH, 0.0, paper.x - SIDE_WIDTH * 2.0, paper.y))
	draw_texture_rect_region(PARCHMENT, Rect2(side + middle, 0.0, side, size.y),
		Rect2(paper.x - SIDE_WIDTH, 0.0, SIDE_WIDTH, paper.y))

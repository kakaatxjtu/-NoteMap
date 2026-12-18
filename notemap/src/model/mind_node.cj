package notemap

/**
 * 数据模型层：思维导图节点与编辑操作模型（含代数数据类型 MindAction）。
 */

/** 思维导图编辑动作（ADT） */
public enum MindAction {
    | AddChild(String, String)      // (parentId, text)
    | AddSibling(String, String)    // (targetId, text)
    | AddRoot(String)               // (text) 新增独立根主题
    | RenameNode(String, String)    // (nodeId, newText)
    | DeleteNode(String)            // (nodeId)
    | ReparentNode(String, String)  // (nodeId, newParentId)
    | MoveUp(String)                // (nodeId) 同级上移一位
    | MoveDown(String)              // (nodeId) 同级下移一位
    | PromoteNode(String)           // (nodeId) 提升一级（变为父节点的同级）
    | DemoteNode(String)            // (nodeId) 降级一级（变为上一兄弟的子节点）
}

/** 思维导图节点（包含结构关系、源 Markdown 行号与自动布局坐标） */
public class MindNode {
    public var id: String
    public var text: String
    public var parentId: String
    public var depth: Int64
    public var lineNo: Int64
    public var kind: String         // "heading" | "list"
    public var level: Int64         // 标题 1..6；列表 100+indent
    public var x: Float64
    public var y: Float64
    public var childCount: Int64

    public init(
        id: String,
        text: String,
        parentId: String,
        depth: Int64,
        lineNo: Int64,
        kind: String,
        level: Int64,
        x: Float64,
        y: Float64,
        childCount: Int64
    ) {
        this.id = id
        this.text = text
        this.parentId = parentId
        this.depth = depth
        this.lineNo = lineNo
        this.kind = kind
        this.level = level
        this.x = x
        this.y = y
        this.childCount = childCount
    }
}

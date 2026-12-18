package notemap

import std.collection.*

/**
 * 数据模型层：Markdown 抽象语法树（使用仓颉代数数据类型 ADT）。
 * 一次解析生成 AST，同时供 HTML 实时预览渲染器与思维导图转换引擎复用。
 */

/** 行内语法节点（ADT） */
public enum InlineNode {
    | PlainText(String)
    | Bold(ArrayList<InlineNode>)
    | Italic(ArrayList<InlineNode>)
    | Strike(ArrayList<InlineNode>)
    | InlineCode(String)
    | Link(String, String) // (展示文本, URL)
}

/** 列表项节点（记录缩进深度、源文档行号与行内 AST） */
public class ListItemNode {
    public var indent: Int64
    public var lineNo: Int64
    public var children: ArrayList<InlineNode>

    public init(indent: Int64, lineNo: Int64, children: ArrayList<InlineNode>) {
        this.indent = indent
        this.lineNo = lineNo
        this.children = children
    }
}

/** 块级语法节点（ADT） */
public enum BlockNode {
    | Heading(Int64, ArrayList<InlineNode>, Int64) // (级别 1..6, 行内节点, 行号)
    | Paragraph(ArrayList<InlineNode>, Int64)      // (行内节点, 行号)
    | UnorderedList(ArrayList<ListItemNode>)
    | OrderedList(ArrayList<ListItemNode>)
    | Quote(ArrayList<InlineNode>, Int64)          // (行内节点, 行号)
    | CodeBlock(String, String, Int64)             // (语言标识, 代码内容, 起始行号)
    | HorizontalRule(Int64)                        // (行号)
}

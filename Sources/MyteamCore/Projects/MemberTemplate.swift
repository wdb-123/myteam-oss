/// Shared by the project editor and in-memory scenarios.
package func newMember(_ duty: String) -> EmployeeForm {
    var form = EmployeeForm()
    form.name = duty == "产品" ? "产品经理" : duty
    form.job = ["运维": "负责环境配置、部署验证、监控、备份与回滚", "产品": "挖掘客户需求，分析竞品和付费意愿，决定先做什么", "研发": "技术开发，交付客户需求，修复缺陷",
                "采购": "找供应商，询价比价，跟进交期和成本", "市场": "市场推广，准备各平台的内容，获取流量和线索",
                "销售": "寻找潜在客户，了解需求，跟进报价和回款", "财务": "记录账单，核算成本、收入和利润"][duty] ?? duty
    return form
}
